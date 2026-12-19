# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/fake_workers"
require "duel/command/runtimes"

# `duel runtimes` (Duel::Command::Runtimes), run as `duel` runs it, with
# its workers faked, and its comparisons and report.
class RuntimesTest < DuelTest
  cover "Duel::Command::Runtimes*"
  cover "Duel::RuntimeComparison*"
  cover "Duel::RuntimeReport*"

  def cli(*argv, env: {}) = Duel::CLI.new(argv, env: env, out: (@out = StringIO.new), err: (@err = StringIO.new))

  NAMED = <<~RUBY
    Duel.configure do |c|
      c.runtime :interpreter, jit: :none
      c.runtime :yjit, jit: :yjit
      c.runtime :plain, env: {"PLAIN" => "1"}
    end
  RUBY

  # `duel runtimes`, in a project of its own: its exit status, what it
  # printed (each time taken as none), and its reports.
  def runtimes(*argv, config: NAMED, env: {})
    dir = FileUtils.mkdir_p(File.join(tmpdir, "project")).first
    File.write(File.join(dir, ".duel.rb"), config)
    json, markdown = %w[r.json r.md].map { |name| File.join(tmpdir, name).tap { |path| FileUtils.rm_f(path) } }
    status = Dir.chdir(dir) { cli("runtimes", "--processes", "5", "--jobs", "1", "--warm", "0", "--json", json, "--markdown", markdown, *argv, env:).run }
    @root = File.realpath(dir)
    [status, @out.string.gsub(/ \d+\.\ds n=\d+ +/, " "), (JSON.parse(File.read(json)) if File.exist?(json)), (File.read(markdown) if File.exist?(markdown))]
  end

  # The engine's JITs are CRuby's, whatever the tests run on.
  def with_fake_workers
    stub(Duel::Rubies, :engine, ->(*) { "ruby" }) { super }
  end

  # A benchmark whose CPU time on the candidate is +ratio+ of the
  # baseline's.
  def timed(workers, name, ratio, **options)
    workers.benchmark(name, **options) do |side, n, _|
      {"timed" => {"cpu" => (n * 100_000 * ((side == "candidate") ? ratio : 1)).to_i}, "counted" => {"allocations" => n}, "heap" => 0}
    end
  end

  def test_two_runtimes
    with_fake_workers do |workers|
      timed(workers, "a", 4)
      timed(workers, "b", 0.25)
      workers.rubies["candidate"] = "another"
      outputs = File.join(tmpdir, "outputs")
      status, out, json, markdown = runtimes("interpreter", "plain", env: {"GITHUB_OUTPUT" => outputs, "DUEL_BASE" => "x", "DUEL_FORCE" => "1",
                                                                           "DUEL_RUBY" => "/x", "DUEL_RUNTIME" => "x"})

      assert_equal 0, status
      assert_equal <<~OUT, out.gsub(/^  ([ab]) +/) { "  #{Regexp.last_match(1)} " }
        Comparing 2 benchmarks, 1 at a time, on plain with interpreter, in #{@root} (a 99.0% interval, over 5 worker processes of each version)
          interpreter: #{RUBY_DESCRIPTION}, jit: none
          plain: another
          a cpu 4.000 [4.000, 4.000] 4.00x slower
          b cpu 0.250 [0.250, 0.250] 4.00x faster

        plain, next to interpreter: as fast (the geometric mean of its benchmarks)
      OUT
      assert_equal <<~MARKDOWN, markdown
        ### 🟢 Duel: plain compared with interpreter

        CPU time, next to `interpreter`'s:

        | benchmark | plain |
        | --- | --- |
        | `a` | 4.00x slower |
        | `b` | 4.00x faster |
        | geometric mean | as fast |

        - `interpreter`: `#{RUBY_DESCRIPTION}, jit: none`
        - `plain`: `another`
      MARKDOWN
      assert_equal ["runtimes", "passed", 0, @root, {"name" => "interpreter", "jit" => "none", "ruby" => RUBY_DESCRIPTION}],
        json.values_at("kind", "status", "exit", "root", "baseline")
      plain = json.fetch("runtimes").first

      assert_equal [1, ["plain", nil, "another"], {"interpreter" => [], "plain" => []}, nil],
        [json.fetch("runtimes").size, plain.values_at("name", "jit", "ruby"), plain.fetch("not_defined"), plain.fetch("cut_short")]
      assert_in_delta 1.0, plain.fetch("geometric_mean")
      assert_kind_of Float, plain.fetch("seconds")
      a = plain.fetch("benchmarks").first

      assert_equal({"ratio" => 4.0, "interval" => [4.0, 4.0], "verdict" => "slower", "baseline" => 100_000.0, "runtime" => 400_000.0, "unit" => "ns"},
        a.fetch("cpu"))
      assert_equal ["a", nil, nil, Integer, Float], [*a.values_at("name", "error", "cant_run_on"), a.fetch("iterations").class, a.fetch("seconds").class]
      refute_path_exists outputs, "it comments on nothing"
      assert_equal 10, workers.made.size, "measured once: no ratio is a regression"
      assert_equal [["base", "interpreter", nil], ["head", "plain", "1"]],
        workers.made.map { |label, *, options| [label[0, 4], *options.fetch(:env).values_at("DUEL_RUNTIME", "PLAIN")] }.uniq.sort
      assert_equal [@root], workers.made.map { |_, root| File.realpath(root) }.uniq, "one tree"
    end
  end

  # With more than one to compare with the first, a table of them all,
  # whose means are of the benchmarks that each was timed on.
  def test_every_runtime_named
    with_fake_workers do |workers|
      timed(workers, "a", 0.5)
      timed(workers, "just here", 0.1, only: "candidate")
      timed(workers, "just there", 0.1, only: "baseline")
      workers.jit = {"candidate" => "yjit"}
      status, out, json, markdown = runtimes(config: NAMED)

      assert_equal 0, status
      assert_includes out, "  not compared: just here, which isn't defined on interpreter\n  not compared: just there, which isn't defined on yjit\n"
      assert_equal <<~OUT, out[/^CPU time.*/m]
        CPU time, next to interpreter's:
          benchmark                yjit          plain
          a                        2.00x faster  2.00x faster
          just here                not compared  not compared
          just there               not compared  not compared
          geometric mean (1 of 3)  2.00x faster  2.00x faster
      OUT
      assert_equal [{"interpreter" => ["just here"], "yjit" => ["just there"]}, {"interpreter" => ["just here"], "plain" => ["just there"]}],
        json.fetch("runtimes").map { |runtime| runtime.fetch("not_defined") }
      assert_includes markdown, "### 🟢 Duel: yjit, plain compared with interpreter\n"
      assert_operator markdown, :end_with?, "\n- just here, which isn't defined on interpreter\n- just there, which isn't defined on yjit\n" \
        "- just there, which isn't defined on plain\n"
      _, out, json = runtimes("--filter", "a")

      refute_includes out, "just"
      assert_equal({"interpreter" => [], "yjit" => []}, json.fetch("runtimes").first.fetch("not_defined"))
    end
  end

  # One is compared with the runner's own Ruby.
  def test_one_runtime
    with_fake_workers do |workers|
      timed(workers, "a", 1.01)
      _, out, json = runtimes("plain")

      assert_includes out, " on plain with this Ruby, in "
      assert_match(/^  a .* same$/, out)
      assert_includes out, "plain, next to this Ruby: 1.01x slower (the geometric mean"
      assert_equal "this Ruby", json.fetch("baseline").fetch("name")
      runtimes("plain", config: "#{NAMED}Duel.configure { |c| c.ruby = #{fake_command(File.join(tmpdir, "other"), "").dump} }")
      ran = workers.made.last(10).to_h { |label, *, options| [label[0, 4], options.fetch(:ruby)] }

      assert_equal [RbConfig.ruby, true], [ran.fetch("base"), ran.fetch("head") != RbConfig.ruby], "whatever c.ruby says"
      refute_includes out, "CPU time, next to"
    end
  end

  def test_a_benchmark_that_fails
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      timed(workers, "b", 3)
      timed(workers, "new", 1)
      %w[head-1 base-1].each { |label| workers.fail(label, "setup", "a") }
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal 1, status
      assert_includes out, "\nERROR a: Duel::Failed: head-1: RuntimeError: oops\n"
      assert_includes out, "plain, next to interpreter: 1.73x slower"
      assert_includes out, "Compared 2 of 3 benchmarks\n"
      assert_match(/^  a +error$/, out)
      assert_equal ["failed", 1], json.values_at("status", "exit")
      assert_equal ["Duel::Failed: head-1: RuntimeError: oops", nil], json.fetch("runtimes").first.fetch("benchmarks").first.values_at("error", "cpu")
      assert_nil json.fetch("runtimes").first.fetch("benchmarks").first.fetch("cant_run_on")
      assert_equal "### 🔻 Duel: 1 benchmark failed\n", markdown.lines.first
      ["| `a` | error |\n", "| geometric mean (2 of 3) | 1.73x slower |\n", "\n- a, on plain: Duel::Failed: head-1: RuntimeError: oops\n"].each { |said| assert_includes markdown, said }
    end
  end

  # One that only one of the two can't run is that runtime's gap, not a
  # failure: the rest are compared, and it's said why.
  def test_a_benchmark_that_one_runtime_cant_run
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      timed(workers, "b", 3)
      timed(workers, "c", 4)
      workers.fail("head-1", "setup", "a")
      workers.fail("base-1", "setup", "b", error: Duel::Failed.new("base-1 worker exited"))
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal [0, "passed"], [status, json.fetch("status")]
      assert_match(/^  a +can't run on plain\n  b +can't run on interpreter\n  c /, out)
      assert_operator out, :end_with?, "\na can't run on plain: RuntimeError: oops\nb can't run on interpreter: worker exited\n" \
        "Compared 1 of 3 benchmarks\nplain, next to interpreter: 4.00x slower (the geometric mean of its benchmarks)\n"
      plain = json.fetch("runtimes").first

      assert_equal [1, 3], plain.values_at("compared", "of")
      assert_equal [["head-1: RuntimeError: oops", "plain"], ["base-1 worker exited", "interpreter"], [nil, nil]],
        plain.fetch("benchmarks").map { |each| each.values_at("error", "cant_run_on") }
      assert_equal "### 🟢 Duel: plain compared with interpreter\n", markdown.lines.first
      ["| `a` | can't run |\n| `b` | not compared |\n", "\n- a, on plain: RuntimeError: oops\n- b, on interpreter: worker exited\n"].each do |said|
        assert_includes markdown, said
      end
    end
  end

  # A file that doesn't load on one of the two leaves out what only the
  # other defines.
  def test_a_file_that_one_runtime_cant_load
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      timed(workers, "logs", 2, only: "baseline")
      workers.broken["candidate"] = {"duel/logs_duel.rb" => "LoadError: no logger"}
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal 0, status
      assert_includes out, "\n  can't load on plain: duel/logs_duel.rb (LoadError: no logger)\n  not compared: logs, which isn't defined on plain\n"
      assert_includes out, "\nCompared 1 of 2 benchmarks\n"
      assert_equal({"interpreter" => {}, "plain" => {"duel/logs_duel.rb" => "LoadError: no logger"}}, json.fetch("runtimes").first.fetch("not_loaded"))
      assert_includes markdown, "\n- #{Duel::Report.escape("duel/logs_duel.rb, which can't load on plain: LoadError: no logger")}\n"
      assert_equal ["1"], workers.made.map { |*, options| options.fetch(:env)["DUEL_PARTIAL"] }.uniq
      workers.broken["baseline"] = {"duel/logs_duel.rb" => "LoadError: no", "duel/b.rb" => "no"}

      assert_equal 2, runtimes("interpreter", "plain").first
      assert_equal "duel: can't load on interpreter or plain: duel/logs_duel.rb (LoadError: no logger)\n", @err.string
      workers.broken["candidate"]["duel/b.rb"] = "why"

      runtimes("interpreter", "plain")

      assert_includes @err.string, "(LoadError: no logger), duel/b.rb (why)\n"
    end
  end

  def test_nothing_that_both_can_run
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      workers.fail("head-1", "setup", "a")
      status, out, _, markdown = runtimes("interpreter", "plain")

      assert_equal 1, status
      assert_includes out, "Compared 0 of 1 benchmark\n"
      assert_equal "### 🔻 Duel: plain compared with interpreter\n", markdown.lines.first
    end
  end

  def test_nothing_timed
    with_fake_workers do |workers|
      # (An iteration allocates all that a sample may, so there's only one
      # a sample, too quick to time. CPU time that never grew would be
      # calibrated for ever.)
      workers.benchmark("a") { |_, n, _| {"timed" => {"cpu" => n}, "counted" => {}, "heap" => n << 30} }
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal [1, nil, nil], [status, json.fetch("runtimes").first.fetch("geometric_mean"), json.fetch("runtimes").first.fetch("benchmarks").first.fetch("cpu")]
      refute_includes out, "next to"
      assert_includes out, "Compared 0 of 1 benchmark\n"
      assert_includes markdown, "| `a` | not timed |\n| geometric mean (0 of 1) | not timed |\n"
    end
  end

  # One that timed nothing takes no other's mean away.
  def test_one_that_timed_nothing
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      first = Duel::Runtime.new("first")
      one = compared(first, Duel::Runtime.new("one"))
      workers.fail("head-1", "setup", "a")
      made = report(compared(first, Duel::Runtime.new("none")), one)

      assert_equal [nil, 2.0], made.to_h.fetch("runtimes").map { |runtime| runtime.fetch("geometric_mean")&.round(3) }
      assert_equal "  geometric mean  not timed  2.00x slower\n", made.text.lines.last
    end
  end

  # Only CPU time is measured: what a benchmark counts, and its peak
  # memory, aren't, and one that's judged on its counts alone isn't timed.
  def test_counts_and_memory
    with_fake_workers do |workers|
      timed(workers, "a", 2, judge: %w[timed counted peak_memory])
      timed(workers, "counts", 2, judge: %w[counted])
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal 0, status
      assert_empty workers.requests("memory")
      refute(workers.requests("sample").any? { |_, _, args| args.fetch(:count) })
      refute(workers.requests("sample").any? { |_, name, _| name == "counts" })
      assert_match(/^  counts +not timed$/, out)
      assert_includes out, "Compared 1 of 2 benchmarks\n"
      assert_includes markdown, "| `counts` | not timed |\n"
      assert_equal Duel::COUNTS_ONLY, json.fetch("runtimes").first.fetch("benchmarks").last.fetch("iterations")
    end
  end

  # One whose workers don't start keeps none of what the others measured,
  # and one whose Ruby can't be found fails before anything's measured.
  def test_a_runtime_that_doesnt_start
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      made = workers.method(:make)
      start = lambda do |label, *args, **options|
        raise Duel::Failed, "#{label} worker exited while loading\nmore" if options.fetch(:env)["DUEL_RUNTIME"] == "yjit"

        made.call(label, *args, **options)
      end
      stub(Duel::WorkerProcess, :new, start) do
        status, out, json, markdown = runtimes

        assert_equal [1, "failed", ["plain"]], [status, json.fetch("status"), json.fetch("runtimes").map { |each| each.fetch("name") }]
        assert_match(/^ERROR yjit wasn't compared: head-\d worker exited while loading/, out)
        assert_match(/\Ahead-\d worker exited while loading\nmore/, json.fetch("not_compared").fetch("yjit"))
        assert_match(/\n- yjit wasn't compared: head-\d worker exited while loading[^\n]*\n\z/, markdown)
        assert_includes markdown, "| `a` | 2.00x slower |\n"
        workers.made.clear

        assert_equal 2, runtimes("interpreter", "yjit").first
        assert_match(/\Aduel: head-\d worker exited while loading/, @err.string)
        status, _, json = runtimes("interpreter", "yjit", "plain", "--filter", "nope")

        assert_equal [1, {}], [status, json.fetch("not_compared").except("yjit")]
      end
      workers.made.clear

      assert_equal 2, runtimes("interpreter", "plain", "ruby-0.0.1").first
      assert_empty workers.made
      assert_includes @err.string, "the runtime ruby-0.0.1 asks for Ruby ruby-0.0.1"
      assert_empty JSON.parse(File.read(File.join(tmpdir, "r.json"))).fetch("not_compared")
    end
  end

  # Nor does one whose prepare block raises, whatever it raises, lose what
  # the others measured.
  def test_a_runtime_that_isnt_prepared
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      {'raise "no bundle"' => "RuntimeError: no bundle", 'raise LoadError, "no file"' => "LoadError: no file", 'raise Duel::Error, "ours"' => "ours",
       'raise "caf\\xE9"' => "RuntimeError: caf\uFFFD", 'raise Duel::Error, "caf\\xE9"' => "caf\uFFFD"}.each do |raises, why|
        config = "#{NAMED}Duel.configure { |c| c.prepare(:version) { |v| #{raises} if v.env['DUEL_RUNTIME'] == 'yjit'; {} } }"
        status, out, json, = runtimes(config: config)

        assert_equal [1, ["plain"], {"yjit" => why}], [status, json.fetch("runtimes").map { |each| each.fetch("name") }, json.fetch("not_compared")]
        assert_includes out, "\nERROR yjit wasn't compared: #{why}\n"
      end
    end
  end

  # However many are compared, the run has one time limit.
  def test_one_time_limit
    comparison = Duel::RuntimeComparison.new(Duel::Config.new(tmpdir), settings(time_limit: 5.0), nil, nil, out: StringIO.new, since: 100.0)

    assert_in_delta 105.0, comparison.send(:deadline)
    given = []
    made = Duel::RuntimeComparison.method(:new)
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      stub(Duel::RuntimeComparison, :new, ->(*args, **options) { (given << options.fetch(:since)) && made.call(*args, **options) }) { runtimes }
    end

    assert_equal [2, 1], [given.size, given.uniq.size]
    assert_in_delta Process.clock_gettime(Process::CLOCK_MONOTONIC), given.first, 60
  end

  # Names and JITs of any length leave both environments as long.
  def test_environments_as_long
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      runtimes("long", "plain", config: 'Duel.configure { |c| c.runtime(:long, jit: :none, options: "-W0") && c.runtime(:plain) }')
      envs = workers.made.map { |*, options| ENV.to_h.merge(options.fetch(:env)).compact }.uniq { |env| env.fetch("DUEL_RUNTIME") }

      assert_equal %w[long plain], envs.map { |env| env.fetch("DUEL_RUNTIME") }.sort
      assert_equal 1, envs.map { |env| [env.size, env.sum { |pair| pair.sum(&:bytesize) }] }.uniq.size
    end
  end

  def test_why
    why = ->(error) { Duel::RuntimeComparison.why(Duel::Result.new("a").tap { |result| result.error = error }) }

    assert_equal ["worker exited", "X: oops", "Duel::Failed: head-1: oops"], ["head-12 worker exited", "base-1: X: oops\n  at", "Duel::Failed: head-1: oops"].map(&why)
  end

  def test_too_close_to_call
    result = Duel::Result.new("a")
    result.timed["cpu"] = {"verdict" => "unsettled", "median" => 1.5}

    assert_equal "too close to call", Duel::RuntimeComparison.verdict(result)
    assert_equal ["1.01x slower", "1.01x faster", "as fast", "as fast"], [1.006, 0.994, 1.004, 0.996].map { |ratio| Duel::RuntimeComparison.speed(ratio) }
  end

  def test_past_the_time_limit
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      status, out, json, markdown = runtimes("interpreter", "plain", "--time-limit", "0.000001")

      assert_equal 1, status
      assert_includes out, "\nTIME LIMIT: the run measured for longer than "
      assert_equal ["a"], json.fetch("runtimes").first.fetch("cut_short").fetch("unmeasured")
      assert_includes markdown, "\n- plain: the run measured for longer than "
    end
  end

  def test_nothing_to_compare
    with_fake_workers do |workers|
      outputs = File.join(tmpdir, "outputs")
      status, out, json, markdown = runtimes("interpreter", "plain", env: {"GITHUB_OUTPUT" => outputs})

      refute_path_exists outputs, "it comments on nothing"
      assert_equal [0, "duel: no benchmark to compare\n"], [status, out.lines.last]
      assert_equal ["runtimes", "nothing_to_compare", "duel: no benchmark to compare", nil, nil, []],
        json.values_at("kind", "status", "message", "root", "baseline", "runtimes")
      assert_equal [0, %w[kind root baseline runtimes]], [json.fetch("exit"), json.keys & %w[kind root baseline runtimes]]
      assert_equal "### ⬜ Duel: nothing to compare\n", markdown.lines.first
      timed(workers, "a", 2)

      assert_equal "duel: no benchmark to compare that matches --filter\n", runtimes("interpreter", "plain", "--filter", "nope")[1].lines.last
      timed(workers, "only", 2, only: "candidate")

      refute_includes runtimes("interpreter", "plain", "--filter", "only")[1], "no benchmark to compare"
    end
  end

  def test_what_it_cant_compare
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      {[] => "no runtimes to compare: give two (duel runtimes +yjit +zjit, say), or name them in .duel.rb (c.runtime)",
       %w[+yjit +yjit +zjit] => "+yjit given more than once",
       %w[+yjit +zjit +yjit +zjit] => "+yjit, +zjit given more than once"}.each do |argv, said|
        assert_equal 2, runtimes(*argv, config: "").first
        assert_equal "duel: #{said}\n", @err.string
        assert_equal [2, nil], JSON.parse(File.read(File.join(tmpdir, "r.json"))).values_at("exit", "root")
      end
      skipped = "Duel.configure { |c| c.measure(\"cpu\", skip: true) }"

      assert_equal 2, runtimes("+none", "+yjit", config: skipped).first
      assert_equal "duel: duel runtimes compares CPU time, which c.measure(\"cpu\", skip: true) leaves out\n", @err.string
      assert_empty workers.made
    end
  end

  def test_options_that_are_duels
    {%w[--base x] => "--base", ["--base", "."] => "--base", %w[--force --ruby x] => "--force, --ruby", %w[--runtime x] => "--runtime"}.each do |argv, said|
      assert_equal 2, cli("runtimes", *argv).run
      assert_equal "duel: invalid option: #{said} (duel runtimes compares one tree on the runtimes it's given)\n", @err.string
    end
  end

  # A runtime may be named as one of duel's own commands is.
  def test_a_runtime_named_as_a_command
    %w[init comment mark-passed badge clean base].each do |name|
      assert_equal 2, cli("runtimes", name, "--force").run
      assert_includes @err.string, "invalid option: --force (duel runtimes compares"
    end
  end

  def test_help
    help = Duel::Command::Runtimes.new([]).send(:parser, Duel::Settings.defaults).help

    assert_operator help, :start_with?, "Usage: duel runtimes [options] [RUNTIME...]\n"
  end

  # A comparison of +first+ with +other+, and its results.
  def compared(first, other, config: Duel::Config.new(tmpdir), **set)
    comparison = Duel::RuntimeComparison.new(config, settings(processes: 5, **set), first, other, out: (@out = StringIO.new))
    [comparison, comparison.run]
  end

  def report(*each) = Duel::RuntimeReport.new(each, failed: {}, settings: settings, exit: 0)

  def test_its_tree
    config = Duel::Config.new(tmpdir)
    root = ->(dir) { Duel::RuntimeComparison.new(config, settings(candidate_dir: dir), nil, nil, out: StringIO.new).root }

    assert_equal [tmpdir, File.expand_path("/other"), File.join(Dir.pwd, "lib")], [nil, "/other", "lib"].map(&root)
  end

  # CPU time alone is judged: the rest can't be compared between Rubies.
  def test_what_it_judges
    judging = Duel::RuntimeComparison.new(Duel::Config.new(tmpdir), settings, nil, nil, out: StringIO.new).send(:judging)
    cpu = {"name" => "cpu"}

    assert_same false, judging.new_on_baseline?(nil), "they run the same code"
    assert_same false, judging.counts?
    assert_equal [cpu], judging.metrics(nil, [{"name" => "allocations"}, cpu, {"name" => "other"}])
  end

  # Means are of the benchmarks timed on every runtime, and names and
  # notes are as Markdown takes them.
  def test_a_report
    with_fake_workers do |workers|
      long = "a | benchmark whose name is longer than the mean's"
      timed(workers, long, 4)
      timed(workers, "shared", 4)
      first = Duel::Runtime.new("in_terpreter", jit: :none)
      workers.jit = {"candidate" => "yjit"}
      one = compared(first, Duel::Runtime.new("y_jit_", jit: :yjit))
      timed(workers, "late", 16)
      timed(workers, "fails", 1)
      %w[head-1 base-1].each { |label| workers.fail(label, "setup", "fails") }
      workers.jit = {"candidate" => "zjit"}
      two = compared(first, Duel::Runtime.new("z", jit: :zjit))
      two.last.find(&:error).error = "<b>one\ntwo"
      made = report(one, two)
      hash = made.to_h

      assert_equal ["none", "yjit", "zjit"], [hash.fetch("baseline"), *hash.fetch("runtimes")].map { |each| each.fetch("jit") }
      hash.fetch("runtimes").each { |each| assert_in_delta 4.0, each.fetch("geometric_mean") }
      benchmarks = hash.fetch("runtimes").last.fetch("benchmarks").to_h { |each| [each.fetch("name"), each] }

      assert_equal [nil, "<b>one\ntwo"], benchmarks.fetch("fails").values_at("cpu", "error")
      assert_equal "  benchmark#{" " * (long.size - 9)}  y_jit_        z\n", made.text.lines[2]
      markdown = made.markdown

      assert_includes markdown, "| #{Duel::Report.code(Duel::Report.cell(long))} | 4.00x slower | 4.00x slower |\n"
      assert_includes markdown, "\n- #{Duel::Report.escape("fails, on z: <b>one")}\n"
      refute_includes markdown, "<b>"
      refute_match(/one\n\n/, markdown, "a list, unbroken")
      assert_equal "### 🟢 Duel: #{Duel::Report.escape("y_jit_ compared with in_terpreter")}\n", report(one).markdown.lines.first
      assert_includes @out.string, "  z: #{RUBY_DESCRIPTION}, jit: zjit\n"
    end
  end

  # --candidate's tree, in place of the project's.
  def test_another_tree
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      other = FileUtils.mkdir_p(File.join(tmpdir, "other")).first
      _, _, json = runtimes("interpreter", "plain", "--candidate", other)

      assert_equal other, json.fetch("root")
      assert_equal [other], workers.made.map { |_, root| root }.uniq
    end
  end

  def test_builds_the_tree
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      built = []
      stub(Duel::Baseline, :build, ->(config, dir, what) { built << [config.class, File.realpath(dir), what] }) do
        runtimes("interpreter", "plain")
        runtimes("interpreter", "plain", "--candidate", tmpdir)
      end

      assert_equal [[Duel::Config, @root, "the tree"], [Duel::Config, File.realpath(tmpdir), "the tree"]], built
    end
  end
end
