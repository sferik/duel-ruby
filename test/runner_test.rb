# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/fake_workers"

# Whole runs, with their worker processes faked (see FakeWorkers): what
# a runner prints and decides.
class RunnerTest < DuelTest
  cover "Duel::Runner*"
  cover "Duel::Side*"

  def candidate = File.join(tmpdir, "candidate")

  def run_duel(workers, config: Duel::Config.new(candidate), **overrides)
    runner = Duel::Runner.new(config, settings(**overrides), File.join(tmpdir, "base"), out: (out = StringIO.new))
    results = elsewhere { runner.run }
    # (Each benchmark's time, and the run's, which a busy machine
    # stretches, as no time.)
    out = out.string.gsub(/ +\d+\.\ds n=/) { |time| "#{" " * (time.size - 7)}0.0s n=" }
    [results, out.gsub(/^(\d+ benchmarks? in )\d+s: /) { "#{Regexp.last_match(1)}0s: " }, runner]
  end

  def line(name, n, measures, mark: " ") = format("%s %-48s %5.1fs n=%-6d %s", mark, name, 0.0, n, measures)

  # A count an iteration: to four figures, or from 9999.5 (where those
  # would be 1e+04) a whole number, not 2.574e+04.
  def test_number
    assert_equal %w[0.5 12 999.5 1000 9999 10000 10000 25736 -25000],
      [0.5, 12, 999.5, 1000.4, 9999.4, 9999.5, 10_000.0, 25_735.6, -25_000.4].map { |v| Duel::Runner.number(v) }
  end

  # Memory, in megabytes to a tenth.
  def test_mb
    assert_equal %w[41.5MB 0.0MB 1024.0MB], [43_515_904, 0, 1 << 30].map { |bytes| Duel::Runner.mb(bytes) }
  end

  # A kind of run's runner (see Duel::Runner) says what it measures, and
  # concludes, its own way, and learns what the workers said of each
  # benchmark and what their DSL methods recorded. One that judges
  # nothing across the board has nothing regressed there.
  def test_a_kind_of_runs_runner
    kind = Class.new(Duel::Runner) do
      def announce(names) = out.puts("Checking #{names.join(", ")} (#{settings.jobs} at a time, in #{config.root})")

      def conclude(results, names) = out.puts("Concluded #{results.size} of #{names.size}")
    end
    with_fake_workers do |workers|
      workers.benchmark("a", meta: {"check" => {"limit" => 2}})
      workers.records = {"checks" => {"b" => {"skipped" => "why"}}}
      runner = kind.new(Duel::Config.new(candidate), settings, File.join(tmpdir, "base"), out: (out = StringIO.new))
      results = elsewhere { runner.run }

      assert_equal ["Checking a (1 at a time, in #{candidate})", "Concluded 1 of 1"], out.string.lines(chomp: true).values_at(0, 2)
      assert_equal({"check" => {"limit" => 2}}, runner.benchmarks.fetch("a").fetch("meta"))
      assert_equal({"checks" => {"b" => {"skipped" => "why"}}}, runner.records)
      assert_equal [{}, true], [runner.across, runner.passed?(results)]
    end
  end

  def test_a_run
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.benchmark("b")
      workers.benchmark("other")
      results, out, runner = run_duel(workers, filter: /\A[ab]\z/)

      assert_equal %w[a b], results.map(&:name)
      assert_equal [
        "Comparing 2 benchmarks, 1 at a time: baseline #{File.join(tmpdir, "base")} against candidate #{candidate} " \
        "(slower: a 99.0% interval above 1.02, over pairs: 3 worker processes of each version are too few for an interval " \
        "over them, which takes 5)",
        line("a", 12, "cpu 1.000 [1.000, 1.000] same  allocations 2"),
        line("b", 12, "cpu 1.000 [1.000, 1.000] same  allocations 2"),
        "",
        "2 benchmarks in 0s: 0 regressed, 0 faster, 0 errors, 0 with a timing too close to the limit to settle"
      ], out.lines(chomp: true)
      assert runner.passed?(results)
      assert_equal({"cpu" => {"median" => 1.0, "interval" => nil, "limit" => 1.005, "benchmarks" => 2, "verdict" => "unsettled"}},
        runner.across)
      assert_empty runner.regressed_across
      assert_equal 6, workers.made.size, "one lane"
      assert_equal 6, workers.log.count { |_, op| op == "stop" }, "stopped"
    end
  end

  # Windows's rate of CPU cycles is measured (see CycleClock.prepare)
  # before any worker starts, to be theirs.
  def test_the_cycle_rate_first
    with_fake_workers do |workers|
      workers.benchmark("a")
      order = []
      make = workers.method(:make)
      stub(Duel::CycleClock, :prepare, -> { order << :prepared }) do
        stub(workers, :make, ->(*args, **options) { (order << :worker) && make.call(*args, **options) }) { run_duel(workers) }
      end

      assert_equal %i[prepared worker], order.uniq
    end
  end

  GB = 1 << 30

  # A run whose memory readings are +readings+, one after another: the
  # first before a worker of each version starts, the next with them
  # started. And the run's settings, and the readings left.
  def fitted(workers, readings, memory: 0, engine: RUBY_ENGINE, limit: nil, **overrides)
    readings = readings.dup
    stub(Duel::Rubies, :engine, ->(_) { engine }) do
      fitted_on(workers, readings, memory, limit:, **overrides)
    end
  end

  def fitted_on(workers, readings, memory, limit: nil, **overrides)
    stub(Duel::Memory, :available, -> { readings.shift }) do
      workers.benchmark("a")
      run = settings(jobs: 2, processes: 8, fit: %i[jobs processes], **overrides)
      out = StringIO.new
      config = Duel::Config.new(candidate)
      config.instance_variable_set(:@worker_memory, memory)
      config.define_singleton_method(:worker_limit) { limit }
      elsewhere { Duel::Runner.new(config, run, File.join(tmpdir, "base"), out:).run }
      [out.string.lines(chomp: true), run, readings]
    end
  end

  # Where a worker of each version takes 1 GB, 2 benchmarks at a time of
  # 8 workers each take 20 GB with HEADROOM: of 16 GB, less RESERVE, that
  # leaves 12 pairs, so 1 at a time.
  def test_fewer_jobs_to_fit_the_memory
    with_fake_workers do |workers|
      lines, run, readings = fitted(workers, [16 * GB, 15 * GB])

      assert_equal "A worker of each version takes 1.0 GB, with its resources, of 16.0 GB available, so to fit: 1 benchmark at a time (not 2)",
        lines.first
      assert_match(/\AComparing 1 benchmark, 1 at a time: /, lines[1])
      assert_equal [1, 8], [run.jobs, run.processes]
      assert_equal 2 + 16, workers.made.size, "a worker of each version, then one lane"
      assert_empty readings
    end
  end

  # Where a lane doesn't fit either, fewer workers in it: 3 GB (less
  # RESERVE) leaves two pairs of 1.25 GB.
  def test_fewer_workers_to_fit_the_memory
    with_fake_workers do |workers|
      lines, run, = fitted(workers, [3 * GB, 2 * GB])

      assert_equal "A worker of each version takes 1.0 GB, with its resources, of 3.0 GB available, so to fit: 1 benchmark at a time (not 2), " \
        "and 1 worker of each version (not 8)", lines.first
      assert_equal [1, 1], [run.jobs, run.processes]
      assert_equal 2 + 2, workers.made.size
    end
  end

  # As many workers as fit, and never none.
  def test_at_least_one_worker
    with_fake_workers do |workers|
      _, run, = fitted(workers, [(3.75 * GB).to_i, (2.75 * GB).to_i])

      assert_equal [1, 2], [run.jobs, run.processes], "2.75 GB (less RESERVE) is two pairs of 1.25 GB"
      _, run, = fitted(workers, [GB / 2, 0])

      assert_equal [1, 1], [run.jobs, run.processes], "none fit"
      _, run, = fitted(workers, [GB + 21, GB + 19], processes: 4)

      assert_equal [1, 4], [run.jobs, run.processes], "2 bytes a pair, HEADROOM over, rounded up to 3: 7 pairs of 21 bytes"
    end
  end

  # An option's jobs or processes stay as it says.
  def test_what_an_option_says_is_kept
    with_fake_workers do |workers|
      lines, run, = fitted(workers, [3 * GB, 2 * GB], fit: %i[jobs])

      assert_equal "A worker of each version takes 1.0 GB, with its resources, of 3.0 GB available, so to fit: 1 benchmark at a time (not 2)",
        lines.first
      assert_equal [1, 8], [run.jobs, run.processes]
      lines, run, = fitted(workers, [3 * GB, 2 * GB], fit: %i[processes])

      assert_equal "A worker of each version takes 1.0 GB, with its resources, of 3.0 GB available, so to fit: 1 worker of each version (not 8)",
        lines.first
      assert_equal [2, 1], [run.jobs, run.processes]
    end
  end

  # What fits stays, and says nothing.
  def test_what_fits
    with_fake_workers do |workers|
      lines, run, = fitted(workers, [64 * GB, 63 * GB])

      assert_match(/\AComparing 1 benchmark, 2 at a time: /, lines.first)
      assert_equal [2, 8], [run.jobs, run.processes]
      _, run, = fitted(workers, [11 * GB, 10 * GB], processes: 4)

      assert_equal [2, 4], [run.jobs, run.processes], "10 GB (less RESERVE) is 8 pairs of 1.25 GB, just"
      _, run, = fitted(workers, [(11 * GB) - 1, (10 * GB) - 1], processes: 4)

      assert_equal [1, 4], [run.jobs, run.processes], "a byte less is 7"
    end
  end

  # Where the plugins say a worker's resources take more than starting
  # them did (a server takes more as it's used), every pair is taken to
  # need that: 2 GB, so of 16 GB, less RESERVE, 7 pairs. Where starting
  # them took more, that, as ever.
  def test_what_the_plugins_say
    with_fake_workers do |workers|
      lines, run, = fitted(workers, [16 * GB, 16 * GB], memory: GB)

      assert_equal "A worker of each version takes 2.0 GB, with its resources, as its plugins say, of 16.0 GB available, so to fit: " \
        "1 benchmark at a time (not 2), and 7 workers of each version (not 8)", lines.first
      assert_equal [1, 7], [run.jobs, run.processes]
      lines, run, = fitted(workers, [16 * GB, 15 * GB], memory: GB / 4)

      assert_equal "A worker of each version takes 1.0 GB, with its resources, of 16.0 GB available, so to fit: 1 benchmark at a time (not 2)",
        lines.first
      assert_equal [1, 8], [run.jobs, run.processes]
      _, run, = fitted(workers, [16 * GB, 17 * GB], memory: GB / 4)

      assert_equal [2, 8], [run.jobs, run.processes], "16 GB (less RESERVE) is 30 pairs of 0.5 GB"
    end
  end

  # Where the plugins say their resources allow so many workers at once
  # (a postgres's System V shared memory segment, of macOS's 32), each
  # version's in every lane: 14 is 7 of each version, so 1 benchmark at
  # a time, of 7 workers each. And at least one of each, in one lane.
  def test_fewer_to_fit_the_plugins_limit
    with_fake_workers do |workers|
      lines, run, = fitted(workers, [64 * GB, 63 * GB], limit: 14)

      assert_equal "Its plugins' resources allow 14 workers at once, as they say, so to fit: 1 benchmark at a time (not 2), " \
        "and 7 workers of each version (not 8)", lines.first
      assert_match(/\AComparing 1 benchmark, 1 at a time: /, lines[1])
      assert_equal [1, 7], [run.jobs, run.processes]
      lines, run, = fitted(workers, [64 * GB, 63 * GB], limit: 16)

      assert_equal "Its plugins' resources allow 16 workers at once, as they say, so to fit: 1 benchmark at a time (not 2)", lines.first
      assert_equal [1, 8], [run.jobs, run.processes]
      _, run, = fitted(workers, [64 * GB, 63 * GB], limit: 3)

      assert_equal [1, 1], [run.jobs, run.processes], "one of each version, as 3 is more than 2"
    end
  end

  # What fits the plugins' limit stays, and says nothing, and the limit
  # holds where the memory can't be told, or the memory says nothing.
  def test_what_fits_the_plugins_limit
    with_fake_workers do |workers|
      lines, run, = fitted(workers, [64 * GB, 63 * GB], limit: 32)

      assert_match(/\AComparing 1 benchmark, 2 at a time: /, lines.first)
      assert_equal [2, 8], [run.jobs, run.processes]
      lines, run, = fitted(workers, [nil], limit: 14)

      assert_equal "Its plugins' resources allow 14 workers at once, as they say, so to fit: 1 benchmark at a time (not 2), " \
        "and 7 workers of each version (not 8)", lines.first
      assert_equal [1, 7], [run.jobs, run.processes]
      lines, run, = fitted(workers, [3 * GB, 2 * GB], limit: 14)

      assert_equal ["A worker of each version takes 1.0 GB, with its resources, of 3.0 GB available, so to fit: 1 benchmark at a time (not 2), " \
        "and 1 worker of each version (not 8)"], lines.grep(/to fit/), "the memory's fewer fit the limit"
      assert_equal [1, 1], [run.jobs, run.processes]
    end
  end

  # Where the jobs or processes given would run more workers at once than
  # the plugins' resources allow, it fails, saying so, and starts none.
  def test_more_than_the_plugins_limit_given
    with_fake_workers do |workers|
      error = assert_raises(Duel::Error) { fitted(workers, [64 * GB, 63 * GB], limit: 14, fit: []) }

      assert_equal "2 at a time of 8 workers of each version run 32 workers at once, but its plugins' resources allow 14, as they say: " \
        "run fewer (--processes, DUEL_PROCESSES or c.processes, and --jobs)", error.message
      assert_empty workers.made, "no workers"
      error = assert_raises(Duel::Error) { fitted(workers, [64 * GB, 63 * GB], limit: 14, fit: %i[jobs]) }

      assert_match(/\A1 at a time of 8 workers of each version run 16 workers at once, but its plugins' resources allow 14/, error.message)
      assert_raises(Duel::Error) { fitted(workers, [64 * GB, 63 * GB], limit: 1) }
    end
  end

  # On TruffleRuby, a worker grows some JIT_GROWTH times as it warms up:
  # where one of each version took 1 GB as they started, each pair needs
  # 2.5 times that, HEADROOM over (3.125 GB), so of 16 GB, less RESERVE,
  # 4 pairs. On either version's engine, as the other's may be CRuby.
  def test_a_jits_growth
    with_fake_workers do |workers|
      lines, run, = fitted(workers, [16 * GB, 15 * GB], engine: "truffleruby")

      assert_equal "A worker of each version takes 1.0 GB, with its resources, as it starts, and some 2.5x that once warm, of " \
        "16.0 GB available, so to fit: 1 benchmark at a time (not 2), and 4 workers of each version (not 8)", lines.first
      assert_equal [1, 4], [run.jobs, run.processes]
      engines = %w[ruby truffleruby]
      _, run, = stub(Duel::Rubies, :engine, ->(_) { engines.shift }) { fitted_on(workers, [16 * GB, 15 * GB], 0) }

      assert_equal [1, 4], [run.jobs, run.processes], "the candidate's"
      engines = %w[truffleruby ruby]
      _, run, = stub(Duel::Rubies, :engine, ->(_) { engines.shift }) { fitted_on(workers, [16 * GB, 15 * GB], 0) }

      assert_equal [1, 4], [run.jobs, run.processes], "the baseline's"
      _, run, = fitted(workers, [16 * GB, 15 * GB], engine: "jruby")

      assert_equal [1, 8], [run.jobs, run.processes], "not JRuby's"
      lines, run, = fitted(workers, [16 * GB, 15 * GB], engine: "truffleruby", memory: 2 * GB)

      assert_match(/takes 4\.0 GB, with its resources, as its plugins say/, lines.first)
      assert_equal [1, 3], [run.jobs, run.processes]
      lines, = with_growth(1.5) { fitted(workers, [16 * GB, 15 * GB], engine: "truffleruby") }

      assert_match(/takes 1\.0 GB, with its resources, as it starts, and some 1\.5x that once warm, /, lines.first)
    end
  end

  # With JIT_GROWTH's TruffleRuby's +growth+.
  def with_growth(growth)
    original = Duel::Runner::JIT_GROWTH
    Duel::Runner.send(:remove_const, :JIT_GROWTH)
    Duel::Runner.const_set(:JIT_GROWTH, {"truffleruby" => growth}.freeze)
    yield
  ensure
    Duel::Runner.send(:remove_const, :JIT_GROWTH)
    Duel::Runner.const_set(:JIT_GROWTH, original)
  end

  # Nothing to fit, no telling what's available, or no telling what the
  # workers took: the settings as they were.
  def test_nothing_fitted
    with_fake_workers do |workers|
      _, run, readings = fitted(workers, [16 * GB], fit: [])

      assert_equal [[2, 8], [16 * GB], 32], [[run.jobs, run.processes], readings, workers.made.size],
        "memory not read, nor workers started for it"
      workers.made.clear
      _, run, = fitted(workers, [nil])

      assert_equal [[2, 8], 32], [[run.jobs, run.processes], workers.made.size]
      [[16 * GB, nil], [16 * GB, 16 * GB], [16 * GB, 17 * GB]].each do |readings|
        workers.made.clear
        _, run, = fitted(workers, readings)

        assert_equal [[2, 8], 2 + 32], [[run.jobs, run.processes], workers.made.size], readings.inspect
      end
    end
  end

  def test_the_candidate_by_default_is_the_configs
    with_fake_workers do |workers|
      workers.benchmark("a")
      runner = Duel::Runner.new(Duel::Config.new(candidate), settings(candidate_dir: File.join(tmpdir, "x", "..", "other"), jobs: 2,
        limit: 1.05, confidence: 0.95), "base", out: (out = StringIO.new))
      elsewhere { runner.run }

      assert_equal "Comparing 1 benchmark, 2 at a time: baseline base against candidate #{File.join(tmpdir, "other")} " \
        "(slower: a 95.0% interval above 1.05, over pairs: 3 worker processes of each version are too few for an interval " \
        "over them, which takes 4)", out.string.lines.first.chomp
      assert_equal 12, workers.made.size, "two lanes"
    end
  end

  # With workers enough, across the board is judged over them too.
  def test_across_the_board_over_workers
    with_fake_workers do |workers|
      8.times { |i| workers.benchmark("b#{i}") }
      _, _, runner = run_duel(workers, processes: 5)

      assert_equal 5, runner.across.dig("cpu", "processes")
    end
  end

  # With workers enough, the interval is over them, and the first line
  # says so. With too few, it says how many it takes, where any of the
  # first twenty would do.
  def test_what_the_interval_is_over
    with_fake_workers do |workers|
      workers.benchmark("a")
      _, out, = run_duel(workers, processes: 5)

      assert_includes out.lines.first, "(slower: a 99.0% interval above 1.02, over 5 worker processes of each version)\n"
      _, out, = run_duel(workers, processes: 1)

      assert_includes out.lines.first, "over pairs: 1 worker process of each version are too few"
      runner = Duel::Runner.new(Duel::Config.new(candidate), settings(confidence: 1.0), "base")

      assert_equal "over pairs: 3 worker processes of each version are too few for an interval over them", runner.send(:interval_over)
    end
  end

  # What's slower is measured again, in fresh lanes, and profiled.
  def test_a_regression
    with_fake_workers do |workers|
      workers.benchmark("a") do |side, n, _|
        candidate = side == "candidate"
        {"timed" => {"cpu" => n * (candidate ? 110_000 : 100_000)}, "counted" => {"allocations" => candidate ? n * 3 : n * 2},
         "heap" => 0, "details" => {"allocations" => candidate ? "3 String" : "2 String"}}
      end
      workers.profile("baseline", {"samples" => 100, "frames" => [["f", 10, 10]]})
      workers.profile("candidate", {"samples" => 110, "frames" => [["f", 20, 20]]})
      results, out, runner = run_duel(workers)
      a = line("a", 11, "cpu 1.100 [1.100, 1.100] slower  allocations 2→3", mark: "!")

      assert_equal [
        out.lines.first.chomp,
        a,
        "",
        "Measuring 1 benchmark that looked worse again, in fresh processes, each 0s or more after the last, up to 3 times each (4 if what's " \
          "slower differs, and once more for each too close to call):",
        a, a, a,
        "",
        "REGRESSION a: worse cpu, allocations in every measurement",
        "  cpu: 100µs → 110µs an iteration (1.10x)",
        "  allocations: 2 → 3 an iteration",
        "  allocations (candidate): 3 String",
        "  allocations (baseline): 2 String",
        "  where the extra CPU went (as a share of the baseline's: in each frame itself, and with what it called):",
        "     +10.0%  +10.0%  f",
        "1 benchmark in 0s: 1 regressed, 0 faster, 0 errors, 0 with a timing too close to the limit to settle"
      ], out.lines(chomp: true)
      refute runner.passed?(results)
      assert_equal 3, results.first.confirmations.size
      assert_equal [["f", 0.1, 0.1]], results.first.profile.fetch("grew")
      assert_equal 6 + (3 * 6) + 2, workers.made.size, "a lane, three more, and one of a worker each to profile"
      assert_equal [["base-1", "a", {n: 11, runs: 500}], ["head-1", "a", {n: 11, runs: 500}]], workers.requests("profile")
    end
  end

  INSTRUCTIONS = FakeWorkers::CPU.merge("name" => "instructions", "unit" => nil, "plural" => nil, "floor" => 100_000, "limit" => 1.01,
    "size_samples" => false)

  # 3% slower in CPU time, and 2% more instructions, but in each
  # measurement one of them is too noisy to settle: CPU time in odd ones,
  # instructions in even ones. No one metric is slower in every
  # measurement, but the candidate is slower in every one.
  def test_slower_on_one_metric_in_some_measurements_and_another_in_the_rest
    with_fake_workers do |workers|
      workers.metrics = [FakeWorkers::CPU, INSTRUCTIONS]
      noisy = 0
      workers.benchmark("a") do |side, n, _|
        measurement = (workers.made.size - 1) / 6 # (each lane's six workers made, in turn)
        cpu, instructions = (side == "candidate") ? [1.03, 1.02] : [1.0, 1.0]
        if side == "candidate"
          noisy += 1
          # (Its pairs' ratios alternate, above and below the limit.)
          swing = noisy.even? ? 0.97 : 1.03
          measurement.even? ? instructions *= swing : cpu *= swing
        end
        {"timed" => {"cpu" => n * 100_000 * cpu, "instructions" => n * 1_000_000 * instructions}, "counted" => {}, "heap" => 0}
      end
      workers.profile("baseline", {"samples" => 100, "frames" => []})
      workers.profile("candidate", {"samples" => 100, "frames" => []})
      results, out, runner = run_duel(workers)
      a = results.first

      assert_equal [%w[cpu], %w[instructions], %w[cpu], %w[instructions], %w[cpu]], [a, *a.confirmations].map(&:slower)
      assert_equal %w[cpu instructions], a.regressed
      refute runner.passed?(results)
      assert_includes out, "\nREGRESSION a: slower in every measurement, by one of cpu, instructions\n  cpu: 100µs → 103µs an iteration"
      assert_includes out, "\n1 benchmark in 0s: 1 regressed, 0 faster, 0 errors, 0 with a timing too close to the limit to settle\n",
        "its unsettled timings aren't counted again"
    end
  end

  # A regression's explanation: each worse measure an iteration, in its
  # unit, and what its metric said (the candidate's first).
  def test_explanations
    runner = Duel::Runner.new(Duel::Config.new(candidate), settings, File.join(tmpdir, "base"), out: StringIO.new)
    r = Duel::Result.new("x")
    r.n = 2
    r.timed["cpu"] = {"verdict" => "slower", "baseline" => 4_000_000, "candidate" => 5_000_000, "median" => 1.25, "unit" => "ns", "plural" => "ns"}
    r.timed["wait"] = {"verdict" => "slower", "baseline" => 3, "candidate" => 9, "median" => 3.0, "unit" => nil, "plural" => nil}
    r.counted["retained"] = {"baseline" => 0, "candidate" => 7, "n" => 2, "per_iteration" => 0, "per_sample" => 0, "unit" => "object", "plural" => "objects"}
    r.memory = {"baseline" => 0, "candidate" => 100 << 20}
    r.note({}, {"details" => {"retained" => "7 Hash"}})
    r.note({"details" => {"retained" => "nothing"}}, {})
    r.confirmations << r.dup

    assert_equal ["cpu: 2ms → 2.5ms an iteration (1.25x)", "wait: 1.5 → 4.5 an iteration (3.00x)",
      "retained: 0 objects → 3.5 objects an iteration", "retained (candidate): 7 Hash", "retained (baseline): nothing"],
      runner.send(:explanation, r)
    r.timed.clear
    r.seconds = 1.0
    r.counted["bytes"] = {"baseline" => 1700, "candidate" => 1700, "n" => 2, "per_iteration" => 0, "per_sample" => 0, "unit" => "B", "plural" => "B"}

    r.counted["round_trips_made"] = {"baseline" => 0, "candidate" => 2, "n" => 2, "per_iteration" => 0, "per_sample" => 0, "unit" => "round trip",
                                     "plural" => "round trips"}
    r.counted["round_trips"] = {"baseline" => 1, "candidate" => 1, "n" => 2, "per_iteration" => 0, "per_sample" => 0, "unit" => "round trip",
                                "plural" => "round trips"}

    assert_match(/  retained 0→3.5 objects  bytes 850 B  round_trips_made 0→1 round trip  round_trips 0.5  peak_memory/,
      runner.send(:line, r), "an iteration, with units on its line, but one its name ends in")
  end

  def test_counts_in_the_plural_but_for_one
    assert_equal ["0 benchmarks", "1 benchmark", "2 benchmarks", "1 query", "3 queries"],
      [[0, "benchmark"], [1, "benchmark"], [2, "benchmark"], [1, "query", "queries"], [3, "query", "queries"]].map { |args| Duel::Runner.count(*args) }
  end

  # Amounts an iteration, in their unit: time in the largest unit it
  # makes at least one of, and a word, singular for one.
  def test_amounts
    runner = Duel::Runner.new(Duel::Config.new(candidate), settings, File.join(tmpdir, "base"), out: StringIO.new)
    amount = lambda do |value, unit, n = 1|
      singular, plural = unit
      runner.send(:amount, value, n, {"unit" => singular, "plural" => plural || singular})
    end

    assert_equal ["2.5µs", "1ms", "999.9µs", "1.5s", "250ns", "0.5ns"],
      [amount[2_500_000, "ns", 1000], amount[1_000_000, "ns"], amount[999_900, "ns"], amount[1_500, "ms"], amount[250, "ns"],
        amount[1, "ns", 2]]
    assert_equal ["5000000", "2.5 B", "3 queries"], [amount[5_000_000, nil, 0], amount[5, "B", 2], amount[3, %w[query queries]]],
      "as of one, of none; in a unit that isn't time"
    assert_equal ["1 row", "1.5 rows", "0 rows", "1 query", "1 B"],
      [amount[2, %w[row rows], 2], amount[3, %w[row rows], 2], amount[0, %w[row rows]], amount[1, %w[query queries]], amount[1, "B"]]
  end

  # A process benchmark that's slower has no profile: its samples are
  # processes of their own.
  def test_a_slower_process_isnt_profiled
    with_fake_workers do |workers|
      workers.benchmark("boot", process: {"command" => %w[boot], "code" => nil, "runs" => nil}) do |side, _, _|
        {"timed" => {"cpu" => (side == "candidate") ? 330_000_000 : 300_000_000}}
      end
      results, out, = run_duel(workers)

      assert_equal %w[cpu], results.first.regressed
      assert_equal Duel::Runner::CONFIRM, results.first.confirmations.size, "one timing: never one more"
      assert_nil results.first.profile
      assert_empty workers.requests("profile")
      assert_includes out, "REGRESSION boot: worse cpu in every measurement\n  cpu: 300ms → 330ms an iteration (1.10x)\n1 benchmark in"
    end
  end

  # Each version prepared once for the run, before its workers: its Ruby,
  # and its prepare(:version) blocks, given the version (and what the
  # blocks before returned, in its environment), whose environment its
  # workers get, and whose processes stop when the run ends.
  def test_each_version_prepared
    config = Duel::Config.new(candidate)
    given = []
    stopped = []
    config.prepare(:version) do |v|
      given << [v.name, v.root, v.ruby, v.dir, v.env]
      v.at_stop { stopped << v.name }
      {"BUNDLE_GEMFILE" => File.join(v.root, "Gemfile")}
    end
    config.prepare(:version) { |v| (given << [v.dir, v.env]) && {"SECOND" => v.cached("t") { |_| nil }} }
    ruby = fake_command(File.join(tmpdir, "bin", "ruby"), "")
    config.ruby = ->(root) { root.end_with?("base") ? ruby : RbConfig.ruby }
    with_fake_workers do |workers|
      workers.benchmark("a")
      lanes = File.join(tmpdir, "lanes")
      made = []
      stub(Duel::Lane, :tmpdir, -> { File.join(lanes, (made << made.size).size.to_s).tap { |dir| FileUtils.mkdir_p(dir) } }) do
        elsewhere { Duel::Runner.new(config, settings, File.join(tmpdir, "base"), out: StringIO.new).run }
      end
      bundle = ->(root) { {"BUNDLE_GEMFILE" => File.join(root, "Gemfile"), "SECOND" => File.join(config.state, "cache", "t")} }

      run = File.join(lanes, "1")

      first = ->(root) { {"BUNDLE_GEMFILE" => File.join(root, "Gemfile")} }

      assert_equal [["base", File.join(tmpdir, "base"), ruby, File.join(run, "base-1"), Duel::Rubies.environment(ruby)],
        [File.join(run, "base-2"), Duel::Rubies.environment(ruby).merge(first.call(File.join(tmpdir, "base")))],
        ["head", candidate, RbConfig.ruby, File.join(run, "head-1"), {}], [File.join(run, "head-2"), first.call(candidate)]], given
      assert_equal %w[head base], stopped, "last first, once the run's done"
      # (Each told it's a worker of `duel`, and its side: see Duel.mode.)
      told = ->(side) { {"DUEL_MODE" => "duel", "DUEL_SIDE" => side} }

      assert_equal({env: Duel::Rubies.environment(ruby).merge(bundle.call(File.join(tmpdir, "base")), told.call("base")), ruby: ruby},
        workers.made.assoc("base-1").last.slice(:env, :ruby))
      assert_equal({env: bundle.call(candidate).merge(told.call("head")), ruby: RbConfig.ruby}, workers.made.assoc("head-1").last.slice(:env, :ruby))
      refute Dir.exist?(File.join(tmpdir, "lanes", "1")), "its directory removed"
    end
  end

  # A kind of run gives its own sides (Runner#sides): here, one tree on
  # two Rubies, the baseline's its own and the candidate's the run's,
  # each with more of its environment, under what Duel sets.
  class TwoRubies < Duel::Runner
    attr_writer :given

    def sides = @given
  end

  def test_sides_of_its_own
    ruby = fake_command(File.join(tmpdir, "bin", "ruby"), "")
    runner = TwoRubies.new(Duel::Config.new(candidate), settings, "/unused", out: StringIO.new)
    runner.given = {"candidate" => Duel::Side.new("candidate", candidate, nil, {"X" => "1"}),
                    "baseline" => Duel::Side.new("baseline", candidate, ruby, {"DUEL_SIDE" => "theirs", "Y" => "2"})}
    with_fake_workers do |workers|
      workers.benchmark("a")
      elsewhere { runner.run }

      assert_equal({env: Duel::Rubies.environment(ruby).merge("Y" => "2", "DUEL_MODE" => "duel", "DUEL_SIDE" => "base"), ruby:, root: candidate},
        workers.made.assoc("base-1").then { |made| made.last.slice(:env, :ruby).merge(root: made[1]) })
      assert_equal({env: {"X" => "1", "DUEL_MODE" => "duel", "DUEL_SIDE" => "head"}, ruby: RbConfig.ruby},
        workers.made.assoc("head-1").last.slice(:env, :ruby))
    end
  end

  # A run's sides are the baseline and the candidate, each named for
  # itself: any others fail, saying so.
  def test_sides_misnamed
    runner = TwoRubies.new(Duel::Config.new(candidate), settings, "/unused", out: StringIO.new)
    runner.given = {"baseline" => Duel::Side.new("baseline", candidate)}
    error = assert_raises(Duel::Error) { runner.run }

    assert_equal "a run's sides are baseline and candidate, not baseline", error.message
    runner.given = {"baseline" => Duel::Side.new("candidate", candidate), "candidate" => Duel::Side.new("candidate", candidate)}
    error = assert_raises(Duel::Error) { runner.run }

    assert_equal 'the baseline side is named "candidate"', error.message
    runner.given = %w[baseline candidate x].to_h { |name| [name, Duel::Side.new(name, candidate)] }

    assert_equal "a run's sides are baseline and candidate, not baseline, candidate, x", assert_raises(Duel::Error) { runner.run }.message
  end

  # `duel`'s sides are the baseline's tree and the candidate's, on the
  # run's Ruby.
  def test_duels_sides
    runner = Duel::Runner.new(Duel::Config.new(candidate), settings, File.join(tmpdir, "base"), out: StringIO.new)

    assert_equal({"baseline" => Duel::Side.new("baseline", File.join(tmpdir, "base")), "candidate" => Duel::Side.new("candidate", candidate)},
      runner.send(:sides))
    runner = Duel::Runner.new(Duel::Config.new(candidate), settings(candidate_dir: "elsewhere"), "base", out: StringIO.new)

    assert_equal [File.expand_path("base"), File.expand_path("elsewhere")], runner.send(:sides).values.map(&:root)
  end

  # A version's preparations wait as long as the run's timeout, and two
  # that set a variable differently fail, naming the version.
  def test_preparations_that_fail
    config = Duel::Config.new(candidate)
    config.prepare(:version) { |_| {"X" => "1"} }
    config.prepare(:version) { |_| {"X" => "2"} }
    with_fake_workers do
      error = assert_raises(Duel::Failed) { Duel::Runner.new(config, settings, "base", out: StringIO.new).run }

      assert_equal "base: two prepare blocks set X (1, 2)", error.message
      config.prepares.fetch(:version).clear
      config.prepare(:version) { |v| v.wait_until { false } }
      error = assert_raises(Duel::Failed) { Duel::Runner.new(config, settings(timeout: 0.01), "base", out: StringIO.new).run }

      assert_equal "base's resource: not ready within 0.01s", error.message
    end
  end

  # --ruby over c.ruby. A Ruby that isn't there fails before any worker
  # starts.
  # Each version's Ruby's engine, as the Ruby says (for a JRuby worker's
  # JVM options: see Rubies.worker_environment).
  def test_each_versions_engine
    jruby = fake_command(File.join(tmpdir, "jruby"), "printf jruby")
    config = Duel::Config.new(candidate)
    runner = Duel::Runner.new(config, settings, "base", out: StringIO.new)
    runner.instance_variable_set(:@dir, tmpdir)

    assert_equal [RUBY_ENGINE] * 2, runner.send(:prepare).values.map(&:engine)
    config.ruby = jruby

    assert_equal %w[jruby jruby], runner.send(:prepare).values.map(&:engine)
  end

  # Both versions run on the run's runtime (--runtime), over c.ruby and
  # --ruby, unless a side has its own, and where a runtime gives no Ruby,
  # on the one each would run on anyway.
  def test_the_runtime
    ruby, other = %w[ruby other].map { |name| fake_command(File.join(tmpdir, name), "printf #{name}$A") }
    prepared = lambda do |runtime, own = nil, **set|
      config = Duel::Config.new(candidate)
      config.ruby = other
      runner = Duel::Runner.new(config, settings(runtime:, **set), "base", out: StringIO.new)
      runner.instance_variable_set(:@dir, tmpdir)
      given = {"baseline" => nil, "candidate" => own}.to_h { |name, its| [name, Duel::Side.new(name, tmpdir, nil, {"OWN" => "1"}, nil, its)] }
      stub(runner, :sides, -> { given }) { runner.send(:prepare) }.values
    end
    runtime = Duel::Runtime.new("r", ruby: ruby, env: {"A" => "r"})
    sides = prepared.call(runtime, ruby: other)

    assert_equal [[ruby, "rubyr", "r", "r", "1", runtime]] * 2,
      sides.map { |side| [side.ruby, side.engine, *side.env.values_at("A", "DUEL_RUNTIME", "OWN"), side.runtime] }
    own = Duel::Runtime.new("own", env: {"A" => "own"})

    assert_equal [[ruby, "r"], [other, "own"]], prepared.call(runtime, own).map { |side| [side.ruby, side.env.fetch("A")] }
    assert_equal ["1", "1"], prepared.call(Duel::Runtime.new("jit", ruby: ruby, jit: :yjit)).map { |side| side.env["RUBY_YJIT_ENABLE"] }
    assert_equal [[other, "other", nil]] * 2, prepared.call(nil).map { |side| [side.ruby, side.engine, side.env["DUEL_RUNTIME"]] }
  end

  # Its options are its workers' alone, not what prepares the version's.
  # (Those that this Ruby reads.)
  def test_the_runtimes_options
    variable = Duel::Runtime::OPTIONS.fetch(RUBY_ENGINE)
    config = Duel::Config.new(candidate)
    seen = []
    config.prepare(:version) { |version| (seen << version.env[variable]) && {variable => "-W1"} }
    runner = Duel::Runner.new(config, settings(runtime: Duel::Runtime.new("r", options: "-W0")), "base", out: StringIO.new)
    runner.instance_variable_set(:@dir, tmpdir)
    sides = runner.send(:prepare).values

    assert_equal [["-W1", "-W1 -W0", "-W2 -W0"]] * 2,
      sides.map { |side| [side.env, side.with_options, side.with_options({variable => "-W2"})].map { |env| env.fetch(variable) } }
    assert_equal [nil, nil], seen
    side = Duel::Side.new("baseline", tmpdir, nil, {"A" => "1"}, "ruby")

    assert_equal({"A" => "1"}, side.with_options, "without a runtime")
  end

  # A collector that they choose is checked before any worker starts.
  def test_a_runtimes_collector
    runtime = Duel::Runtime.new("r", options: "-J-XX:+UseG1GC")
    side = Duel::Side.new("baseline", tmpdir, "/jruby", {}, "jruby", runtime)
    config = Duel::Config.new(candidate)
    given = []
    stub(Duel::Rubies, :worker_environment, ->(env, *, **) { given << env }) do
      Duel::Runner.new(config, settings, "base", out: StringIO.new).send(:check_gc, side)
    end

    assert_includes given.first.fetch("JRUBY_OPTS"), "-J-XX:+UseG1GC"
  end

  def test_says_the_runtime
    with_fake_workers do |workers|
      workers.benchmark("a")
      _, out, = run_duel(workers, runtime: Duel::Runtime.new("plain"))

      assert_equal "  on the runtime plain: #{RUBY_DESCRIPTION}", out.lines(chomp: true)[1]
    end
  end

  # One that only the baseline defines isn't measured, and one that only
  # the candidate does is, as new.
  def test_benchmarks_that_one_version_defines
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.benchmark("old", only: "baseline")
      workers.benchmark("new", only: "candidate")
      workers.broken["candidate"] = {"a.rb" => "why"}
      results, _, runner = run_duel(workers)

      assert_equal %w[a new], results.map(&:name)
      assert_equal({"baseline" => ["old"], "candidate" => ["new"]}, runner.only_on)
      assert_equal({"baseline" => {}, "candidate" => {"a.rb" => "why"}}, runner.broken)
    end
  end

  # What nothing set is the default of the Rubies the versions run on: a
  # JVM's where either is one, and CRuby's where neither is, whatever the
  # runner's own is. What was set stays.
  def test_defaults_by_the_versions_engines
    prepared = lambda do |engines, **set|
      run = settings(jobs: 100, processes: 100, timeout: 100.0, by_engine: %i[jobs processes timeout], **set)
      runner = Duel::Runner.new(Duel::Config.new(candidate), run, "base", out: StringIO.new)
      runner.instance_variable_set(:@dir, tmpdir)
      stub(Etc, :nprocessors, -> { 16 }) { stub(Duel::Rubies, :engine, ->(_) { engines.shift }) { runner.send(:prepare) } }
      [run.jobs, run.processes, run.timeout]
    end

    assert_equal [8, 12, 60.0], prepared.call(%w[ruby ruby])
    assert_equal [8, 12, 60.0], prepared.call(%w[ruby zruby]), "no JVM"
    assert_equal [4, 8, 300.0], prepared.call(%w[ruby jruby])
    assert_equal [4, 8, 300.0], prepared.call(%w[truffleruby ruby])
    assert_equal [4, 100, 100.0], prepared.call(%w[ruby jruby], by_engine: %i[jobs]), "those set stay"
  end

  # A version's prepares get the timeout of both versions' Rubies, as
  # they're found before any runs.
  def test_the_engines_defaults_before_the_prepares
    config = Duel::Config.new(candidate)
    timeouts = []
    run = settings(timeout: 1.0, by_engine: %i[timeout])
    config.prepare(:version) { (timeouts << run.timeout) && {} }
    runner = Duel::Runner.new(config, run, "base", out: StringIO.new)
    runner.instance_variable_set(:@dir, tmpdir)
    engines = %w[ruby jruby]
    stub(Duel::Rubies, :engine, ->(_) { engines.shift }) { runner.send(:prepare) }

    assert_equal [300.0, 300.0], timeouts
  end

  def test_engine_defaults
    assert_equal [0.0, 12, 2, 60.0], Duel::EngineDefaults.for("ruby").to_a
    assert_equal [60.0, 8, 4, 300.0], Duel::EngineDefaults.for("ruby", "jruby").to_a
    assert_equal [1, 1, 2], [1, 2, 5].map { |cpus| Duel::EngineDefaults::NATIVE.jobs(cpus) }, "one at least"
    assert_empty Duel::Settings.defaults.by_engine
  end

  # A collector turned off (c.gc = :off) fails on TruffleRuby, whose
  # collector can't be, before any worker starts: on JRuby, it's Epsilon.
  def test_no_collector_on_truffleruby
    truffleruby = fake_command(File.join(tmpdir, "truffleruby"), "printf truffleruby")
    config = Duel::Config.new(candidate)
    config.gc = :off
    runner = Duel::Runner.new(config, settings, "base", out: StringIO.new)
    runner.instance_variable_set(:@dir, tmpdir)
    jruby = config.ruby = fake_command(File.join(tmpdir, "jruby"), "printf jruby")

    assert_equal %w[jruby jruby], runner.send(:prepare).values.map(&:engine)
    prepared = []
    config.prepare(:version) { |version| (prepared << version.name) && {} }
    error = with_env("JRUBY_OPTS" => "-J-XX:+UseG1GC") { assert_raises(Duel::Error) { runner.send(:prepare) } }

    assert_equal "c.gc = :off runs JRuby's workers with the Epsilon collector, and JRUBY_OPTS chooses another (-J-XX:+UseG1GC): " \
      "take it out", error.message
    assert_empty prepared, "before anything of the version starts"
    config.ruby = truffleruby
    error = assert_raises(Duel::Error) { runner.send(:prepare) }

    assert_equal "c.gc = :off: the baseline's Ruby (#{truffleruby}) is TruffleRuby, whose collector can't be turned off: " \
      "set c.gc to :between_samples or :anytime for it", error.message
    config.gc = :anytime

    assert_equal %w[truffleruby truffleruby], runner.send(:prepare).values.map(&:engine)
    config.gc = :off
    config.ruby = jruby
    config.prepare(:version) { {"JRUBY_OPTS" => "-J-XX:+UseZGC"} }
    error = assert_raises(Duel::Error) { runner.send(:prepare) }

    assert_equal "c.gc = :off runs JRuby's workers with the Epsilon collector, and JRUBY_OPTS chooses another (-J-XX:+UseZGC): " \
      "take it out", error.message, "a version's prepares set, before any worker starts"
  end

  def test_each_versions_ruby_as_the_settings_say
    config = Duel::Config.new(candidate)
    config.ruby = "/nope/a"
    with_fake_workers do |workers|
      error = assert_raises(Duel::Error) { Duel::Runner.new(config, settings(ruby: "/nope/b"), "base", out: StringIO.new).run }

      assert_equal "the baseline's Ruby (/nope/b) isn't there", error.message
      error = assert_raises(Duel::Error) { Duel::Runner.new(config, settings, "base", out: StringIO.new).run }

      assert_equal "the baseline's Ruby (/nope/a) isn't there", error.message
      assert_empty workers.made
    end
  end

  # Each version's Ruby is shown when they differ.
  def test_different_rubies
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.rubies["candidate"] = "ruby 4.0.0"
      _, out, = run_duel(workers)

      assert_equal ["  baseline on #{RUBY_DESCRIPTION}", "  candidate on ruby 4.0.0"], out.lines(chomp: true)[1, 2]
    end
  end

  # The plugins the configuration used are shown, in the order used.
  def test_plugins
    with_fake_workers do |workers|
      workers.benchmark("a")
      config = Duel::Config.new(candidate)
      config.define_singleton_method(:plugins) { %i[rails postgresql] }
      _, out, runner = run_duel(workers, config: config)

      assert_equal "  with plugins rails, postgresql", out.lines(chomp: true)[1]
      assert_equal %i[rails postgresql], runner.plugins
      _, out, runner = run_duel(workers)

      assert_empty runner.plugins
      refute_includes out, "plugins"
    end
  end

  # Only what's slower in time is profiled.
  def test_more_allocations_arent_profiled
    with_fake_workers do |workers|
      workers.benchmark("a") do |side, n, _|
        {"timed" => {"cpu" => n * 100_000}, "counted" => {"allocations" => (side == "candidate") ? n * 3 : n}, "heap" => 0}
      end
      results, out, = run_duel(workers)

      assert_equal %w[allocations], results.first.regressed
      assert_nil results.first.profile
      assert_empty workers.requests("profile")
      assert_includes out, "REGRESSION a: worse allocations in every measurement\n  allocations: 1 → 3 an iteration\n1 benchmark in"
    end
  end

  # A little slower at every benchmark: not enough for any one, but
  # across the board, measured again to be sure.
  def test_slower_across_the_board
    with_fake_workers do |workers|
      names = Array.new(8) { |i| "b#{i}" }
      names.each { |name| workers.benchmark(name) }
      workers.per_iteration["candidate"] = 101_000
      results, out, runner = run_duel(workers)

      assert results.all?(&:passed?)
      assert_includes out, "\nMeasuring every benchmark again, in fresh processes: slower across the board in cpu?\n" \
        "#{line("b0", 12, "cpu 1.010 [1.010, 1.010] same  allocations 2")}\n"
      assert_includes out, "across the board: cpu 1.010 [1.010, 1.010] slower (limit 1.0050, 8 benchmarks)\n" \
        "REGRESSION across the board: cpu slower in both measurements\n"
      assert_equal %w[cpu], runner.regressed_across
      refute runner.passed?(results)
      assert_equal 12, workers.made.size, "a lane for each measurement"
    end
  end

  # Faster at a benchmark: measured again, Duel::Runner::CONFIRM times, to be
  # as sure that it improved as a regression is before it fails.
  def test_faster
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.per_iteration["candidate"] = 90_000
      results, out, runner = run_duel(workers)

      assert runner.passed?(results)
      assert runner.faster?(results)
      assert_equal %w[cpu], results.first.improved
      assert_equal 3, results.first.rechecks.size
      assert_includes out, "\nMeasuring 1 benchmark that looked faster again, in fresh processes, up to 3 times each:\n" \
        "#{line("a", 12, "cpu 0.900 [0.900, 0.900] faster  allocations 2")}\n"
      assert_includes out, "\nIMPROVEMENT a: faster cpu in every measurement\n" \
        "1 benchmark in 0s: 0 regressed, 1 faster, 0 errors, 0 with a timing too close to the limit to settle\n"
      assert_equal 24, workers.made.size, "a lane for each of the 4 measurements"
    end
  end

  # Every one that looked faster is measured again.
  def test_every_one_faster_measured_again
    with_fake_workers do |workers|
      %w[a b c d e].each { |name| workers.benchmark(name) }
      workers.per_iteration["candidate"] = 90_000
      results, out, = run_duel(workers)

      assert_equal [%w[cpu]] * 5, results.map(&:improved)
      assert_equal [3] * 5, results.map { |r| r.rechecks.size }
      assert_includes out, "\nMeasuring 5 benchmarks that looked faster again, in fresh processes, up to 3 times each:\n"
    end
  end

  # A run that failed reports it without measuring what looked faster
  # again.
  def test_faster_where_another_failed
    with_fake_workers do |workers|
      workers.benchmark("a") { |side, n, _| {"timed" => {"cpu" => n * ((side == "baseline") ? 100_000 : 90_000)}, "counted" => {}, "heap" => 0} }
      workers.benchmark("b") { |side, n, _| {"timed" => {"cpu" => n * ((side == "baseline") ? 100_000 : 110_000)}, "counted" => {}, "heap" => 0} }
      workers.profiler = false
      results, out, runner = run_duel(workers)

      refute runner.passed?(results)
      refute runner.faster?(results), "none measured again"
      assert_equal [[], %w[cpu]], results.map(&:regressed)
      assert_empty results.first.rechecks
      assert_empty results.first.improved
      refute_includes out, "looked faster"
      assert_includes out, "REGRESSION b"
    end
  end

  # Faster where one benchmark is and another is the same.
  def test_faster_at_one_benchmark
    with_fake_workers do |workers|
      workers.benchmark("a") { |side, n, _| {"timed" => {"cpu" => n * ((side == "baseline") ? 100_000 : 90_000)}, "counted" => {}, "heap" => 0} }
      workers.benchmark("b")
      results, _, runner = run_duel(workers)

      assert_equal [%w[cpu], []], results.map(&:improved)
      assert runner.faster?(results)
    end
  end

  # Faster at more than one timing: each of them.
  def test_faster_at_more_than_one_timing
    with_fake_workers do |workers|
      workers.metrics = [FakeWorkers::CPU, FakeWorkers::CPU.merge("name" => "instructions")]
      workers.benchmark("a") do |side, iterations, _label|
        time = iterations * ((side == "baseline") ? 100_000 : 90_000)
        {"timed" => {"cpu" => time, "instructions" => time}, "counted" => {}, "heap" => 0}
      end
      results, out, = run_duel(workers)

      assert_equal %w[cpu instructions], results.first.improved
      assert_includes out, "\nIMPROVEMENT a: faster cpu, instructions in every measurement\n"
    end
  end

  # Once it's done, a run removes the builds that the ones it used
  # replace (see Duel::Resource.evict).
  def test_replaced_builds_removed
    config = Duel::Config.new(candidate)
    cache = File.join(config.state, "cache")
    FileUtils.mkdir_p(File.join(cache, "server-0.1-0123456789abcdef"))
    config.prepare(:version) { |v| v.cached("server-0.2-1123456789abcdef") { |_| nil } && {} }
    with_fake_workers do |workers|
      workers.benchmark("a")
      run_duel(workers, config: config)
    end

    assert_equal ["server-0.2-1123456789abcdef"], Dir.children(cache)
  end

  # Past its time limit, a run measures nothing more: what it hasn't
  # measured is an error, and it fails.
  def test_a_run_out_of_time
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.benchmark("b")
      results, out, runner = run_duel(workers, time_limit: 0.0)

      assert_equal ["not measured: the run reached its time limit (0s, --time-limit)"] * 2, results.map(&:error)
      refute runner.passed?(results)
      assert_equal({"unmeasured" => %w[a b], "unconfirmed" => [], "across" => false, "unimproved" => []}, runner.cut_short)
      assert_includes out, "ERROR b: not measured: the run reached its time limit (0s, --time-limit)\n" \
        "TIME LIMIT: the run measured for longer than 0s, --time-limit: 2 benchmarks not measured. Raise --time-limit, " \
        "or make the slowest benchmarks quicker to settle\n2 benchmarks in"
      assert_empty workers.requests("sample"), "nothing measured"
    end
  end

  # A run is out of time once it has measured for longer than its limit,
  # by the monotonic clock, from when it began: whatever the clock read
  # then (a machine that started a moment ago reads little).
  def test_out_of_time_by_the_clock
    now = 1_000_000.0
    clock = ->(id) { (id == Process::CLOCK_MONOTONIC) ? now : flunk("the monotonic clock") }
    runner = stub(Process, :clock_gettime, clock) { Duel::Runner.new(Duel::Config.new(candidate), settings(time_limit: 10.0), tmpdir) }
    stub(Process, :clock_gettime, clock) do
      refute_predicate runner, :out_of_time?, "just begun"
      now += 10.0

      refute_predicate runner, :out_of_time?, "at its limit"
      now += 0.5

      assert_predicate runner, :out_of_time?, "past it"
    end
  end

  # A run's time is from when it runs, not from when its Runner was made.
  def test_timed_from_when_it_runs
    with_fake_workers do |workers|
      workers.benchmark("a")
      long_ago = ->(*) { -7200.0 }
      runner = stub(Process, :clock_gettime, long_ago) do
        Duel::Runner.new(Duel::Config.new(candidate), settings(time_limit: 3600.0), File.join(tmpdir, "base"), out: StringIO.new)
      end
      elsewhere { runner.run }

      assert_nil runner.cut_short
      assert_operator runner.seconds, :<, 3600
    end
  end

  # Within its time limit, a run does everything (and says nothing of it).
  def test_a_run_within_its_time_limit
    with_fake_workers do |workers|
      workers.benchmark("a")
      results, out, runner = run_duel(workers, time_limit: 3600.0)

      assert_predicate results.first, :passed?
      assert_nil runner.cut_short
      refute_includes out, "TIME LIMIT"
    end
  end

  # Slower across the board, with no time left to measure every
  # benchmark again: slower, judged on the one measurement.
  def test_slower_across_the_board_out_of_time
    with_fake_workers do |workers|
      names = Array.new(8) { |i| "b#{i}" }
      names.each { |name| workers.benchmark(name) }
      workers.per_iteration["candidate"] = 101_000
      runner = Duel::Runner.new(Duel::Config.new(candidate), settings, File.join(tmpdir, "base"), out: (out = StringIO.new))
      asked = 0
      runner.define_singleton_method(:out_of_time?) { (asked += 1) > names.size }
      results = elsewhere { runner.run }

      assert_includes out.string, "\nSlower across the board in cpu, not measured again: the run reached its time limit " \
        "(1800s, --time-limit)\n"
      assert_includes out.string, "REGRESSION across the board: cpu slower, not measured again (the run reached its time limit)\n" \
        "TIME LIMIT: the run measured for longer than 1800s, --time-limit: across the board judged without measuring again."
      assert_equal %w[cpu], runner.regressed_across
      refute runner.passed?(results)
      assert_equal({"unmeasured" => [], "unconfirmed" => [], "across" => true, "unimproved" => []}, runner.cut_short)
      assert_equal 6, workers.made.size, "one lane: none to measure again"
    end
  end

  def test_out_by_default
    with_fake_workers do |workers|
      workers.benchmark("a")
      out, = capture_io { elsewhere { Duel::Runner.new(Duel::Config.new(candidate), settings, "base").run } }

      assert_match(/^1 benchmark in \d+s: /, out)
    end
  end

  # A benchmark that fails is an error, and the next gets a new lane.
  def test_errors
    with_fake_workers do |workers|
      workers.benchmark("broken")
      workers.benchmark("gone")
      workers.benchmark("works")
      workers.fail("head-1", "setup", "broken")
      workers.fail("head-1", "setup", "gone", error: Errno::EPIPE.new)
      results, out, runner = run_duel(workers)

      assert_equal ["Duel::Failed: head-1: RuntimeError: oops", "Errno::EPIPE: Broken pipe", nil], results.map(&:error)
      assert_equal ["  #{"broken".ljust(48)} error", "  #{"gone".ljust(48)} error"], out.lines(chomp: true)[1, 2]
      assert_includes out, "\nERROR broken: Duel::Failed: head-1: RuntimeError: oops\nERROR gone: Errno::EPIPE: Broken pipe\n"
      assert_includes out, "3 benchmarks in 0s: 0 regressed, 0 faster, 2 errors"
      assert_equal 18, workers.made.size, "a new lane after each error"
      assert_equal 18, workers.log.count { |_, op| op == "stop" }
      refute runner.passed?(results)
    end
  end

  # A lane whose workers won't start again after an error (one doesn't
  # load within the timeout, say): the benchmark it was for is an error,
  # and the next tries again, so the run measures what it can.
  def test_a_lane_that_wont_start_again
    with_fake_workers do |workers|
      workers.benchmark("broken")
      workers.benchmark("next")
      workers.benchmark("works")
      workers.fail("head-1", "setup", "broken")
      made = 0
      workers.define_singleton_method(:make) do |label, *args, **options|
        raise Duel::Failed, "head-1 worker didn't load within 60s" if label == "head-1" && (made += 1) == 2

        super(label, *args, **options)
      end
      results, out, runner = run_duel(workers)

      assert_equal ["Duel::Failed: head-1: RuntimeError: oops", "Duel::Failed: head-1 worker didn't load within 60s", nil], results.map(&:error)
      assert_includes out, "3 benchmarks in 0s: 0 regressed, 0 faster, 2 errors"
      assert_equal workers.made.size, workers.log.count { |_, op| op == "stop" }, "every worker that started stopped"
      refute runner.passed?(results)
    end
  end

  # A benchmark measured past the run's time limit stops after the sample
  # it's taking: unmeasured, as one it never started.
  def test_cut_short_while_measuring
    with_fake_workers do |workers|
      workers.benchmark("a")
      runner = Duel::Runner.new(Duel::Config.new(candidate), settings(time_limit: 0.5), File.join(tmpdir, "base"), out: StringIO.new)
      # (Windows's cycle rate, measured here by the real clock, if no
      # test before this one in this process has measured it.)
      Duel::CycleClock.prepare
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      # (Past the limit once it has taken a sample.)
      late = ->(id) { (id == Process::CLOCK_MONOTONIC) ? started + workers.requests("sample").size.clamp(0, 1) : 0.0 }
      results = stub(Process, :clock_gettime, late) { elsewhere { runner.run } }

      assert_equal ["not measured: the run reached its time limit (1s, --time-limit)"], results.map(&:error)
      assert_equal %w[a], runner.cut_short.fetch("unmeasured")
      assert_equal 2, workers.requests("sample").size, "the one pair it began"
    end
  end

  # A name longer than the column's width widens it, for every line.
  def test_a_long_name
    with_fake_workers do |workers|
      long = "a benchmark whose name is longer than the column it's printed in"
      workers.benchmark(long)
      workers.benchmark("b")
      _, out, = run_duel(workers)

      assert_equal [format("  %-*s   0.0s n=", long.size, long), format("  %-*s   0.0s n=", long.size, "b")], out.lines[1, 2].map { |line| line[0, long.size + 12] }
    end
  end

  # What a lane's thread raises is raised once every lane's thread has
  # ended: one still starting workers would leave them running.
  def test_every_lane_ends_before_an_error_is_raised
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)
    ended = []
    started = Queue.new
    failing = Object.new
    failing.define_singleton_method(:compare) { |*| started.pop && raise(ArgumentError, "a bug") }
    slow = Object.new
    slow.define_singleton_method(:compare) { |name| (started << true) && sleep(0.2) && (ended << name) && raise(ArgumentError, "another") }
    error = assert_raises(ArgumentError) { runner.send(:measure_all, [failing, slow], %w[a b]) }

    assert_equal "a bug", error.message
    assert_equal 1, ended.size, "the slower lane's, ended too"
  end

  # What a lane's thread raises is raised whichever lane it is, the
  # first or not.
  def test_a_later_lanes_error_is_raised
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)
    runner.define_singleton_method(:line, &:name)
    started = Queue.new
    fine = Object.new
    fine.define_singleton_method(:compare) { |name| started.pop && Duel::Result.new(name) }
    failing = Object.new
    failing.define_singleton_method(:compare) { |*| (started << true) && raise(ArgumentError, "a bug") }
    error = assert_raises(ArgumentError) { runner.send(:measure_all, [fine, failing], %w[a b]) }

    assert_equal "a bug", error.message
  end

  # Ctrl-C (or a cancelled job's SIGTERM) as the lanes measure stops the
  # run at once: it's the waiting thread's to raise, not a lane's to wait
  # for.
  def test_interrupted_while_measuring
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)
    started = Queue.new
    release = Queue.new
    busy = Object.new
    busy.define_singleton_method(:compare) { |name| (started << true) && release.pop && Duel::Result.new(name) }
    measuring = Thread.new { runner.send(:measure_all, [busy], %w[a]) }
    measuring.report_on_exception = false
    started.pop
    measuring.raise(Interrupt)

    # (Within 5s, while its lane still measures: a join that times out
    # raises nothing.)
    assert_raises(Interrupt) { measuring.join(5) }
  ensure
    release&.close
  end

  # Ctrl-C as a lane's thread opens a lane (a benchmark before failed,
  # say) ends that thread before the run stops its lanes: left running,
  # it would open the lane after, and nothing would stop it.
  def test_interrupted_while_a_lane_opens
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)
    opening = Queue.new
    release = Queue.new
    # (Slow to end once killed: the run waits for it.)
    runner.define_singleton_method(:open_lane) do
      (opening << Thread.current) && release.pop
    ensure
      sleep 0.05
    end
    lanes = [nil]
    measuring = Thread.new { runner.send(:measure_all, lanes, %w[a]) }
    measuring.report_on_exception = false
    lane_thread = opening.pop
    measuring.raise(Interrupt)

    assert_raises(Interrupt) { measuring.join(5) }
    refute_predicate lane_thread, :alive?, "ended before measure_all raised"
    assert_equal [nil], lanes
  ensure
    release&.close
  end

  # Measuring every benchmark again (see #judge_across), one the time
  # limit stopped gets no line: it isn't an error, as the line would say.
  # The first time, it is, and gets one.
  def test_cut_short_measuring_again
    [[false, %w[a b]], [true, %w[a]]].each do |again, printed|
      lane = Object.new
      lane.define_singleton_method(:compare) { |name| (name == "a") ? Duel::Result.new(name) : raise(Duel::TimeUp, "the run reached its time limit") }
      lane.define_singleton_method(:stop) { nil }
      runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: (out = StringIO.new))
      runner.define_singleton_method(:line, &:name)
      # (The first time, as #compare_all measures: without again:.)
      results = again ? runner.send(:measure_all, [lane], %w[a b], again:) : runner.send(:measure_all, [lane], %w[a b])

      assert_equal printed, out.string.lines(chomp: true), "again: #{again}"
      assert_equal [nil, "not measured: the run reached its time limit (1800s, --time-limit)"], results.map(&:error)
    end
  end

  # Once a lane's thread fails, the others take no more benchmarks: what
  # they'd measure would be thrown away as the run raises.
  def test_no_more_taken_once_a_lane_fails
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)
    runner.define_singleton_method(:line, &:name)
    taken = []
    started = Queue.new
    failing = Object.new
    failing.define_singleton_method(:compare) { |*| started.pop && raise(ArgumentError, "a bug") }
    slow = Object.new
    slow.define_singleton_method(:compare) { |name| (taken << name) && (started << true) && sleep(0.1) && Duel::Result.new(name) }
    assert_raises(ArgumentError) { runner.send(:measure_all, [failing, slow], %w[a b c d e f]) }

    # (The one it took as the other failed: either lane's thread can take
    # the first, where threads run at once, as JRuby's do.)
    assert_equal 1, taken.size, taken.inspect
    assert_includes %w[a b], taken.first
  end

  def test_other_errors_are_raised
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.fail("head-1", "setup", error: ArgumentError.new("a bug"))

      _, err = capture_io { assert_raises(ArgumentError) { run_duel(workers) } }

      assert_empty err, "raised, not reported as well"
      assert Thread.report_on_exception, "only the lanes' threads'"
      assert_equal 6, workers.log.count { |_, op| op == "stop" }, "its lane stopped"
    end
  end

  def test_lines
    with_fake_workers do |workers|
      workers.benchmark("skipped")
      workers.fail("base-1", "setup", "skipped", error: Duel::Failed.new("base-1: NameError: no"))
      workers.benchmark("more", judge: %w[timed counted peak_memory]) do |side, n, _|
        {"timed" => {"cpu" => n * 100_000}, "counted" => {"allocations" => (side == "baseline") ? n : n + 1}, "heap" => 0}
      end
      workers.peaks("baseline", *[1 << 20] * 12)
      workers.peaks("candidate", *[3 << 19] * 12)
      _, out, = run_duel(workers)

      assert_equal "  #{"skipped".ljust(48)} skipped: not on the baseline (base-1: NameError: no)", out.lines[1].chomp
      assert_equal line("more", 12, "cpu 1.000 [1.000, 1.000] same  allocations 1→1.083  peak_memory 1.0MB→1.5MB"),
        out.lines[2].chomp
    end
  end

  def test_unsettled
    with_fake_workers do |workers|
      workers.benchmark("a") { |side, n, _| {"timed" => {"cpu" => n * ((side == "baseline") ? 100_000 : 102_000)}, "counted" => {}, "heap" => 0} }
      _, out, = run_duel(workers)

      assert_includes out, "1 benchmark in 0s: 0 regressed, 0 faster, 0 errors, 1 with a timing too close to the limit to settle"
    end
  end
end

# A suspect's confirmations: it fails only if every one agrees, and the
# first that clears it ends them.
class ConfirmTest < DuelTest
  cover "Duel::Runner*"

  # Its results, in turn: :time_up for one cut short at the time limit.
  FakeLane = Struct.new(:results) do
    def compare(_name) = results.shift.tap { |result| raise Duel::TimeUp, "the run reached its time limit" if result == :time_up }
  end

  # A result with these verdicts: of CPU time, or by metric.
  def suspect(verdicts, name = "x")
    Duel::Result.new(name).tap do |r|
      (verdicts.is_a?(Hash) ? verdicts : {"cpu" => verdicts}).each do |metric, verdict|
        r.timed[metric] = {"verdict" => verdict, "median" => 1.0, "interval" => [1.0, 1.0], "pairs" => 10}
      end
      r.n = 1
      r.seconds = 0.0
    end
  end

  def confirm(*verdicts, first: "slower", out: StringIO.new, **overrides)
    lane = FakeLane.new(verdicts.map { |v| suspect(v) })
    result = suspect(first)
    runner = @runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings(**overrides), tmpdir, out: out)
    @slept = clock(runner)
    original = Duel::Lane.method(:open)
    Duel::Lane.define_singleton_method(:open) { |*, &block| block.call(lane) }
    begin
      elsewhere { runner.send(:confirm, [result]) }
    ensure
      Duel::Lane.define_singleton_method(:open, original)
    end
    result
  end

  # Runs +runner+ on a clock of its own, at +now+, which its waits move
  # on (each one's seconds in what it returns): the run started a second
  # before, and x was measured last now.
  def clock(runner, now: 1000.0)
    slept = []
    runner.instance_variable_set(:@started, now - 1)
    runner.instance_variable_get(:@ended)["x"] = now
    runner.define_singleton_method(:monotonic) { now }
    runner.define_singleton_method(:sleep) { |seconds| (slept << seconds) && (now += seconds) }
    slept
  end

  # Each measurement again is CONFIRM_GAP seconds after the last, saying
  # so.
  def test_measured_again_after_a_gap
    out = StringIO.new
    result = confirm("slower", "slower", "slower", out: out, confirm_gap: Duel::Runner::CONFIRM_GAP)

    assert_equal 3, result.confirmations.size
    assert_equal [60.0] * 3, @slept
    assert_in_delta(60.0, Duel::Settings.defaults.confirm_gap)
    assert_includes out.string, "\nMeasuring 1 benchmark that looked worse again, in fresh processes, each 60s or more after the last, " \
      "up to 3 times each (4 if what's slower differs, and once more for each too close to call):\n"
  end

  # Suspects take turns: one's wait is another's measurement, and one
  # measured long enough ago is measured at once.
  def test_suspects_take_turns
    lane = Object.new
    measured = []
    queues = {"x" => [suspect("slower"), suspect("same")], "y" => %w[slower slower slower].map { |v| suspect(v, "y") }}
    lane.define_singleton_method(:compare) { |name| (measured << name) && queues.fetch(name).shift }
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings(confirm_gap: 60.0), tmpdir, out: StringIO.new)
    slept = clock(runner)
    runner.instance_variable_get(:@ended)["y"] = 1000.0 - 90
    suspects = [suspect("slower"), suspect("slower", "y")]
    stub(Duel::Lane, :open, ->(*, &block) { block.call(lane) }) { elsewhere { runner.send(:confirm, suspects) } }

    assert_equal %w[x y x y y], measured
    assert_equal [60.0] * 3, slept, "y measured at once, after x"
    assert_equal [2, 3], suspects.map { |r| r.confirmations.size }, "x cleared in its second"
  end

  # Where a wait would end past the run's time limit, a suspect is judged
  # on what it has, without waiting. (One ending at the limit is waited.)
  def test_a_wait_past_the_time_limit
    out = StringIO.new
    lane = FakeLane.new([suspect("slower"), suspect("slower")])
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings(time_limit: 120.0, confirm_gap: 60.0), tmpdir, out: out)
    slept = clock(runner)
    runner.instance_variable_set(:@started, 940.0)
    result = suspect("slower")
    stub(Duel::Lane, :open, ->(*, &block) { block.call(lane) }) { elsewhere { runner.send(:confirm, [result]) } }

    assert_equal [60.0], slept
    assert_equal 1, result.confirmations.size
    assert_includes out.string, "judged on 2 measurements: the run reached its time limit (120s, --time-limit)\n"
  end

  # Out of time by now, a suspect measured long ago is judged on what it
  # has, though it was past its gap long before the time limit.
  def test_measured_long_ago_and_out_of_time_now
    out = StringIO.new
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings(time_limit: 100.0, confirm_gap: 60.0), tmpdir, out: out)
    slept = clock(runner)
    runner.instance_variable_set(:@started, 800.0)
    runner.instance_variable_get(:@ended)["x"] = 810.0
    result = suspect("slower")
    stub(Duel::Lane, :open, ->(*) { flunk "measured again" }) { elsewhere { runner.send(:confirm, [result]) } }

    assert_empty slept
    assert_includes out.string, "judged on 1 measurement: the run reached its time limit (100s, --time-limit)\n"
  end

  # A suspect no longer looking worse isn't measured again.
  def test_only_suspects_still_looking_worse
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)
    clock(runner)
    cleared = suspect("same")
    stub(Duel::Lane, :open, ->(*) { flunk "measured again" }) { elsewhere { runner.send(:confirm, [cleared]) } }

    assert_empty cleared.confirmations
  end

  # A measurement notes when it ended, a failed one too.
  def test_a_measurement_notes_when_it_ended
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)
    clock(runner, now: 5.0)

    assert_equal "Duel::Failed: gone", runner.send(:attempt, "y") { raise Duel::Failed, "gone" }.error
    assert_nil runner.send(:attempt, "z") { raise Duel::TimeUp, "the run reached its time limit" }, "cut short"
    assert_equal({"x" => 5.0, "y" => 5.0, "z" => 5.0}, runner.instance_variable_get(:@ended))
  end

  # Past the run's time limit, a suspect is judged on the measurements it
  # has: worse in every one, it fails.
  def test_out_of_time
    out = StringIO.new
    result = confirm("slower", "slower", "slower", out: out, time_limit: 0.0)

    assert_empty result.confirmations
    assert_equal %w[cpu], result.regressed
    assert_equal "  #{"x".ljust(48)} judged on 1 measurement: the run reached its time limit (0s, --time-limit)\n",
      out.string.lines.last
    assert_equal({"unmeasured" => [], "unconfirmed" => ["x"], "across" => false, "unimproved" => []}, @runner.cut_short)
    assert_equal "the run measured for longer than 0s, --time-limit: 1 benchmark judged without measuring every one again. " \
      "Raise --time-limit, or make the slowest benchmarks quicker to settle", @runner.cut_short_note
  end

  # A measurement again that reaches the time limit before it ends: the
  # suspect is judged on the measurements it has.
  def test_out_of_time_while_measuring_again
    out = StringIO.new
    lane = FakeLane.new([suspect("slower"), :time_up])
    result = suspect("slower")
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: out)
    clock(runner)
    deadlines = []
    open = ->(*, deadline:, judging:, measuring:, &block) { (deadlines << [deadline, judging, measuring]) && block.call(lane) }
    stub(Duel::Lane, :open, open) { elsewhere { runner.send(:confirm, [result]) } }

    assert_equal 1, result.confirmations.size
    assert_equal %w[cpu], result.regressed
    assert_includes out.string, "judged on 2 measurements: the run reached its time limit (1800s, --time-limit)\n"
    assert_equal ["x"], runner.cut_short.fetch("unconfirmed")
    assert_equal [[999.0 + 1800, Duel::Judging::DUEL, Duel::Measuring::DUEL]] * 2, deadlines, "the run's, and its judging and measuring"
  end

  # Out of time after a confirmation: judged on both measurements.
  def test_out_of_time_after_a_confirmation
    out = StringIO.new
    lane = FakeLane.new([suspect("slower")])
    result = suspect("slower")
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: out)
    clock(runner)
    asked = 0
    runner.define_singleton_method(:out_of_time?) { |*| (asked += 1) > 1 }
    stub(Duel::Lane, :open, ->(*, &block) { block.call(lane) }) { elsewhere { runner.send(:confirm, [result]) } }

    assert_equal 1, result.confirmations.size
    assert_equal %w[cpu], result.regressed
    assert_includes out.string, "judged on 2 measurements: the run reached its time limit (1800s, --time-limit)\n"
  end

  def test_every_confirmation_agrees
    result = confirm("slower", "slower", "slower", "slower")

    assert_equal 3, result.confirmations.size
    assert_equal %w[cpu], result.regressed
  end

  # Slower in CPU time in one measurement, in instructions in the next:
  # slower in time in all of them takes one more.
  def test_slower_on_one_metric_or_another
    slower = ->(metric) { {"cpu" => "unsettled", "instructions" => "unsettled", metric => "slower"} }
    result = confirm(slower["instructions"], slower["cpu"], slower["instructions"], slower["cpu"], slower["cpu"],
      first: slower["cpu"])

    assert_equal 4, result.confirmations.size
    assert_equal %w[cpu instructions], result.regressed
  end

  def test_the_first_that_clears_it_ends_them
    result = confirm("slower", "same", "slower")

    assert_equal 2, result.confirmations.size
    assert_empty result.regressed
  end

  # One too close to call neither confirms it nor clears it: it's
  # measured once more instead, up to Duel::Runner::CONFIRM times more.
  def test_one_too_close_to_call_is_measured_again
    out = StringIO.new
    result = confirm("slower", "unsettled", "slower", "slower", out: out)

    assert_equal 3, result.confirmations.size
    assert_equal 1, result.close_calls.size
    assert_equal %w[cpu], result.regressed
    assert_equal 1, out.string.scan("unsettled  (too close to call: once more)\n").size
    result = confirm("unsettled", "unsettled", "unsettled", "unsettled", "slower")

    assert_equal 3, result.close_calls.size
    assert_equal 1, result.confirmations.size
    assert_empty result.regressed, "the fourth, cleared"
  end

  # A suspect whose next measurement is +again+'s: the result, the run's
  # runner and its output.
  def confirm_with(result = suspect("slower"), &again)
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: (out = StringIO.new))
    runner.instance_variable_set(:@across, {})
    runner.instance_variable_get(:@ended)[result.name] = 0.0 # (measured long ago: no wait)
    stub(Duel::Lane, :open, again) { elsewhere { runner.send(:confirm, [result]) } }
    [result, runner, out.string]
  end

  # Workers that won't start to measure a suspect again, or fail as they
  # do, neither confirm it nor clear it: it's an error, so the run fails.
  def test_a_suspect_that_cant_be_measured_again
    [Duel::Failed.new("no"), Errno::ENOENT.new("ruby"), IOError.new("closed"), RuntimeError.new("refused")].each do |error|
      result, runner, out = confirm_with { |*| raise error }

      assert_equal "looked worse (cpu), and couldn't be measured again: #{error.class}: #{error}", result.error
      assert_empty result.confirmations
      assert_empty result.close_calls
      refute runner.passed?([result])
      assert_equal "  #{"x".ljust(48)} error\n", out.lines.last
    end
  end

  def test_a_suspect_whose_worker_dies_as_its_measured_again
    died = Object.new
    died.define_singleton_method(:compare) { |_| raise Duel::Failed, "died" }
    result, runner, = confirm_with(suspect({"cpu" => "slower", "wall" => "slower"})) { |*, &block| block.call(died) }

    assert_equal "looked worse (cpu, wall), and couldn't be measured again: Duel::Failed: died", result.error
    refute runner.passed?([result])
  end

  # After one that agreed.
  def test_a_suspect_that_cant_be_measured_a_second_time
    lanes = [FakeLane.new([suspect("slower")])]
    result, runner, = confirm_with { |*, &block| lanes.empty? ? raise(Duel::Failed, "no") : block.call(lanes.shift) }

    assert_equal 1, result.confirmations.size
    assert_equal "looked worse (cpu), and couldn't be measured again: Duel::Failed: no", result.error
    refute runner.passed?([result])
  end

  # A benchmark that looked faster, measured again as +verdicts+ say.
  def improve(*verdicts, out: StringIO.new, **overrides)
    lane = FakeLane.new(verdicts.map { |v| (v == :time_up) ? v : suspect(v) })
    result = suspect("faster")
    runner = @runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings(**overrides), tmpdir, out: out)
    stub(Duel::Lane, :open, ->(*, &block) { block.call(lane) }) { elsewhere { runner.send(:improve, [result]) } }
    result
  end

  def test_every_measurement_again_agrees_it_improved
    result = improve("faster", "faster", "faster", "faster")

    assert_equal 3, result.rechecks.size
    assert_equal %w[cpu], result.improved
  end

  def test_the_first_that_clears_an_improvement_ends_them
    result = improve("faster", "same", "faster")

    assert_equal 2, result.rechecks.size
    assert_empty result.improved
  end

  # Past the run's time limit, it measures nothing more: what it didn't
  # measure again that often didn't improve.
  def test_out_of_time_it_improved_on_nothing
    out = StringIO.new
    result = improve("faster", time_limit: 0.0, out: out)

    assert_empty result.rechecks
    assert_empty result.improved
    assert_empty out.string, "nothing it'd measure"
    assert_equal({"unmeasured" => [], "unconfirmed" => [], "across" => false, "unimproved" => ["x"]}, @runner.cut_short)
    assert_equal "the run measured for longer than 0s, --time-limit: 1 benchmark that looked faster not measured again as often as it " \
      "takes to say. Raise --time-limit, or make the slowest benchmarks quicker to settle", @runner.cut_short_note
  end

  # Out of time after a measurement again: what it has isn't enough.
  def test_out_of_time_after_a_measurement_again
    lane = FakeLane.new([suspect("faster")])
    result = suspect("faster")
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: (out = StringIO.new))
    asked = 0
    runner.define_singleton_method(:out_of_time?) { (asked += 1) > 2 }
    stub(Duel::Lane, :open, ->(*, &block) { block.call(lane) }) { elsewhere { runner.send(:improve, [result]) } }

    assert_equal 1, result.rechecks.size
    assert_empty result.improved
    assert_includes out.string, "Measuring 1 benchmark that looked faster again"
    assert_equal %w[x], runner.cut_short.fetch("unimproved")
  end

  # A measurement again that reaches the time limit before it ends: what
  # it has isn't enough.
  def test_out_of_time_while_measuring_it_again
    result = improve("faster", :time_up, "faster")

    assert_equal 1, result.rechecks.size
    assert_empty result.improved
    assert_equal %w[x], @runner.cut_short.fetch("unimproved")
  end

  # Workers that won't start to measure it again: an error, so it didn't
  # improve, and the run goes on.
  def test_workers_that_wont_start_to_measure_it_again
    [Duel::Failed.new("no"), Errno::ENOENT.new("ruby"), IOError.new("closed"), RuntimeError.new("refused")].each do |error|
      result = suspect("faster")
      runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: (out = StringIO.new))
      stub(Duel::Lane, :open, ->(*) { raise error }) { elsewhere { runner.send(:improve, [result]) } }

      assert_equal ["#{error.class}: #{error}"], result.rechecks.map(&:error)
      assert_equal %w[x], result.rechecks.map(&:name)
      assert_empty result.improved
      assert_includes out.string, "error\n"
    end
  end
end

# What a runner does where profiles can't be had.
class UnavailableTest < DuelTest
  cover "Duel::Runner*"

  def runner_with_lane(lane)
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)
    original = Duel::Lane.method(:open)
    Duel::Lane.define_singleton_method(:open) { |*, **, &block| block.call(lane) }
    yield runner
  ensure
    Duel::Lane.define_singleton_method(:open, original)
  end

  # Past the time limit, a regression isn't profiled: no workers start
  # only to stop.
  def test_no_profile_past_the_time_limit
    result = Duel::Result.new("x")
    result.n = 1
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings(time_limit: 1.0), tmpdir, out: StringIO.new)
    runner.instance_variable_set(:@started, -1e9)
    other = Duel::Result.new("y")
    other.n = 1
    stub(Duel::Lane, :open, ->(*, **) { flunk "workers started" }) { runner.send(:profile, [result, other]) }

    assert_equal [{"unavailable" => "the run reached its time limit (1s, --time-limit)"}] * 2, [result.profile, other.profile]
  end

  # One that reaches the time limit as its workers start says so, as one
  # past it does.
  def test_a_profile_cut_short_by_the_time_limit
    result = Duel::Result.new("x")
    result.n = 1
    late = Object.new
    late.define_singleton_method(:profile) { |*| raise Duel::TimeUp, "the run reached its time limit" }
    runner_with_lane(late) { |runner| elsewhere { runner.send(:profile, [result]) } }

    assert_equal({"unavailable" => "the run reached its time limit (#{settings.time_limit.round}s, --time-limit)"}, result.profile)
  end

  def test_a_regression_without_a_profile
    result = Duel::Result.new("x")
    result.n = 1
    no_profiler = Object.new
    no_profiler.define_singleton_method(:profile) { |*| nil }
    runner_with_lane(no_profiler) { |runner| elsewhere { runner.send(:profile, [result]) } }

    assert_equal({"unavailable" => Duel::Profile::UNAVAILABLE}, result.profile)
    failing = Object.new
    failing.define_singleton_method(:profile) { |*| raise Duel::Failed, "worker exited" }
    runner_with_lane(failing) { |runner| elsewhere { runner.send(:profile, [result]) } }

    assert_equal({"unavailable" => "Duel::Failed: worker exited"}, result.profile)
    # Its workers wouldn't start, whatever raised (a prepare block, say).
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)
    stub(Duel::Lane, :open, ->(*, **) { raise "refused" }) { elsewhere { runner.send(:profile, [result]) } }

    assert_equal({"unavailable" => "RuntimeError: refused"}, result.profile)
    deadlines = []
    clock = ->(*, deadline:, **) { (deadlines << deadline) && nil }
    stub(Duel::Lane, :open, clock) { elsewhere { runner.send(:profile, [result]) } }

    assert_equal [runner.send(:deadline)], deadlines, "the run's"
  end

  # A lane that measures has the run's deadline, and its judging and
  # measuring: by default, `duel`'s.
  def test_a_lanes_deadline_and_judging
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)

    assert_same Duel::Judging::DUEL, runner.send(:judging)
    assert_same Duel::Measuring::DUEL, runner.send(:measuring)
    judging = Duel::Judging.new
    measuring = Duel::Measuring.new
    runner.define_singleton_method(:judging) { judging }
    runner.define_singleton_method(:measuring) { measuring }
    opened = stub(Duel::Lane, :new, ->(*, deadline:, judging:, measuring:) { [deadline, judging, measuring] }) { runner.send(:open_lane) }

    assert_equal [runner.send(:deadline), judging, measuring], opened
  end

  def test_profile_lines
    runner = Duel::Runner.new(Duel::Config.new(tmpdir), settings, tmpdir, out: StringIO.new)

    assert_empty runner.send(:profile_lines, nil)
    assert_equal ["profile: no"], runner.send(:profile_lines, {"unavailable" => "no"})
    assert_equal ["where the extra CPU went (as a share of the baseline's: in each frame itself, and with what it called):",
      "   +11.5%  +18.0%  Slow#work"], runner.send(:profile_lines, {"grew" => [["Slow#work", 0.115, 0.18]], "gc" => 0.0})
    assert_equal "   +50.0%          in garbage collection, apart from the code",
      runner.send(:profile_lines, {"grew" => [], "gc" => 0.5}).last, "apart, when it changed"
  end
end

class ProfileTest < DuelTest
  cover "Duel::Profile*"

  def test_the_frames_whose_share_grew_most
    base = {"samples" => 100, "frames" => [["a", 50, 90], ["b", 10, 10], ["c", 40, 40]]}
    candidate = {"samples" => 130, "frames" => [["a", 50, 120], ["b", 20, 20], ["d", 30, 30], ["c", 30, 30]]}
    profile = Duel::Profile.new("baseline" => base, "candidate" => candidate)
    grew = [["d", 0.3, 0.3], ["b", 0.1, 0.1]]

    assert_equal grew, profile.grew, "the most gained first; a held, c lost"
    assert_equal grew, profile.to_h.fetch("grew")
    assert_equal base, profile.to_h.fetch("baseline")
    assert_equal candidate, profile.to_h.fetch("candidate")
  end

  # Garbage collection isn't the benchmark's code: what it gained is
  # apart, not ranked with the frames.
  def test_garbage_collection_apart
    base = {"samples" => 100, "frames" => [["(garbage collection)", 10, 30], ["(sweeping)", 20, 20], ["a", 70, 70]]}
    candidate = {"samples" => 150, "frames" => [["(garbage collection)", 20, 75], ["(marking)", 30, 30], ["(sweeping)", 25, 25],
      ["a", 75, 75]]}
    profile = Duel::Profile.new("baseline" => base, "candidate" => candidate)

    assert_equal [["a", 0.05, 0.05]], profile.grew
    assert_in_delta 0.45, profile.gc, 1e-12
    assert_in_delta 0.45, profile.to_h.fetch("gc"), 1e-12
    assert_in_delta(-0.45, Duel::Profile.new("baseline" => candidate, "candidate" => base).gc * 1.5, 1e-12, "or lost")
    none = {"samples" => 100, "frames" => [["a", 70, 70]]}

    assert_in_delta 0.0, Duel::Profile.new("baseline" => none, "candidate" => none).gc, 1e-12
    assert_in_delta 0.75, Duel::Profile.new("baseline" => none, "candidate" => candidate).gc, 1e-12, "none before"
    assert_in_delta(-0.3, Duel::Profile.new("baseline" => base, "candidate" => none).gc, 1e-12, "none after")
  end

  # StackProf's samples, each with its stack (outermost first): those of
  # the benchmark's work, inside Harness#iterate, and of garbage
  # collection are kept. A sample starting or stopping isn't, nor is the
  # worker's own work, nor what's paused: an untimed block, and an around
  # block's own work. An iteration inside its around block is kept, all
  # but pausing and resuming around it, and an untimed block inside it.
  def test_a_profile_of_stackprofs_samples
    names = {1 => "Duel::Worker#profile", 2 => "Duel::Harness#run", 3 => "Duel::Harness#iterate", 4 => "Sample.work",
             5 => "Sample.helper", 6 => "Duel::ProfileSample#start", 7 => "Duel::ProfileSample#pause",
             8 => "Duel::ProfileSample#stop", 9 => "(garbage collection)", 10 => "(sweeping)", 11 => "Sample.work",
             12 => "Untimed.work", 13 => "Duel::Iteration#run", 14 => "Around.undo", 15 => "Duel::Harness#iteration",
             16 => "Duel::Iteration#call", 17 => "Duel::ProfileSample#unpause"}
    raw = [
      5, 1, 2, 3, 4, 5, 4, # the work, and what it called (4 samples)
      4, 1, 2, 3, 4, 2, # the work itself
      4, 1, 2, 3, 11, 1, # the same method, from another place
      5, 1, 2, 3, 4, 4, 3, # a recursive call
      1, 1, 7, # the worker's
      3, 1, 2, 6, 1, # starting
      5, 1, 2, 3, 7, 12, 9, # untimed
      3, 1, 2, 8, 1, # stopping
      2, 9, 10, 2, # collecting
      1, 9, 1,
      6, 1, 2, 3, 13, 7, 14, 5, # around each iteration
      7, 1, 2, 3, 13, 7, 16, 17, 2, # resuming and pausing around an iteration
      9, 1, 2, 3, 13, 7, 16, 17, 15, 4, 3, # an iteration
      10, 1, 2, 3, 13, 7, 16, 17, 15, 7, 12, 4 # untimed, inside an iteration
    ]
    profile = Duel::Profile.of({frames: names.transform_values { |name| {name: name} }, raw: raw})
    iteration = %w[Duel::Iteration#run Duel::ProfileSample#pause Duel::Iteration#call Duel::ProfileSample#unpause
      Duel::Harness#iteration].map { |name| [name, 0, 3] }

    assert_equal 16, profile.fetch("samples")
    assert_equal [["Duel::Worker#profile", 0, 13], ["Duel::Harness#run", 0, 13], ["Duel::Harness#iterate", 0, 13],
      ["Sample.work", 9, 13], ["(garbage collection)", 1, 3], ["Sample.helper", 4, 4], ["(sweeping)", 2, 2], *iteration].sort,
      profile.fetch("frames").sort
    assert_equal profile.fetch("frames").map(&:last).sort.reverse, profile.fetch("frames").map(&:last), "most total first"
    assert_equal({"samples" => 0, "frames" => []}, Duel::Profile.of({frames: {}}), "no samples, no raw")
  end

  def test_a_baseline_without_samples
    profile = Duel::Profile.new("baseline" => {"samples" => 0, "frames" => []}, "candidate" => {"samples" => 3, "frames" => [["x", 3, 4]]})

    assert_equal [["x", 3.0, 4.0]], profile.grew
  end

  def test_keeps_the_top_frames
    frames = Array.new(300) { |i| ["f#{i}", 1, 1] }
    more = frames.map { |frame, own, total| [frame, own + 1, total + 1] }
    profile = Duel::Profile.new("baseline" => {"samples" => 300, "frames" => frames}, "candidate" => {"samples" => 600, "frames" => more})

    assert_equal Duel::Profile::KEPT, profile.to_h.fetch("baseline").fetch("frames").size
    assert_equal Duel::Profile::KEPT, profile.to_h.fetch("candidate").fetch("frames").size
    assert_equal Duel::Profile::TOP, profile.grew.size
  end
end
