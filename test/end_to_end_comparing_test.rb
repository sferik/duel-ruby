# frozen_string_literal: true

require_relative "support/end_to_end"

# Comparing two versions: the same code passes, and slower code, or code
# that allocates more, fails.
class EndToEndComparingTest < DuelTest
  include EndToEnd

  # The duel command, on two directories.
  def test_the_duel_command
    base = project(File.join(tmpdir, "base"))
    candidate = project(File.join(tmpdir, "candidate"))
    # (Twice the work, four times under a JIT or on Windows, whose timings
    # on a shared machine swing too far to tell twice from noise every
    # time.)
    slower = project(File.join(tmpdir, "slower"), work: (Duel::JIT_WARM.zero? && !windows?) ? 6000 : 12_000)
    # (On a JIT's engine, 3 workers of each version, not the default 8:
    # TruffleRuby's grow to some 1.5 GB each as they warm up, and 16 of
    # them ran a CI runner out of memory.)
    fewer = Duel::JIT_WARM.zero? ? [] : %w[--processes 3]
    # (No waits between its confirmations: see ConfirmTest.)
    unwaiting = Duel::Settings.defaults.tap { |s| s.confirm_gap = 0.0 }
    duel = lambda do |dir, *options|
      out = StringIO.new
      status = stub(Duel::Settings, :defaults, -> { unwaiting.dup }) do
        Dir.chdir(dir) { Duel::CLI.new(["--base", base, "--jobs", "1", *fewer, *options], env: {}, out: out).run }
      end
      [status, out.string]
    end

    assert_equal 0, duel.call(candidate).first
    # (Its report, each worker's median and all, shown where it fails.)
    report = File.join(tmpdir, "report.json")
    status, out = duel.call(slower, "--json", report)

    assert_equal 1, status, "#{out}#{File.read(report) if File.exist?(report)}"
    assert_includes out, "REGRESSION work"
  end

  # RUBY_ZJIT_ENABLE=1, the runner's, turns ZJIT on in every worker,
  # where this Ruby has it. Where it doesn't, the run fails, saying so,
  # rather than measure without it.
  def test_zjit_turned_on
    skip "CRuby's JIT" unless RUBY_ENGINE == "ruby"

    base = project(File.join(tmpdir, "base"))
    candidate = project(File.join(tmpdir, "candidate"))
    out = StringIO.new
    err = StringIO.new
    begin
      ENV["RUBY_ZJIT_ENABLE"] = "1"
      status = Dir.chdir(candidate) do
        Duel::CLI.new(["--base", base, "--jobs", "1", "--processes", "3"], env: {}, out: out, err: err).run
      end
    ensure
      ENV.delete("RUBY_ZJIT_ENABLE")
    end
    if defined?(RubyVM::ZJIT)
      assert_equal 0, status, out.string + err.string
      assert_includes out.string, "1 benchmark in"
    else
      assert_equal 2, status
      assert_includes err.string, "duel: the baseline's workers run no JIT, not ZJIT as RUBY_ZJIT_ENABLE asks, on #{RUBY_DESCRIPTION}: " \
        "a Ruby before 4.0, or one built without ZJIT, ignores RUBY_ZJIT_ENABLE"
    end
  end

  def test_the_same_code_passes
    base = project(File.join(tmpdir, "base"))
    candidate = project(File.join(tmpdir, "candidate"))
    # (On JRuby, 5 workers of each version, the fewest judged by how they
    # differ from each other: one JVM can run the same code several times
    # slower than the next until its JIT catches up, as it may not in so
    # short a warm-up on a busy machine. Judged over pairs, as fewer are,
    # that looked like a slowdown.)
    results, out = compare(base, candidate, processes: (RUBY_ENGINE == "jruby") ? 5 : 3)

    assert_equal ["work"], results.map(&:name)
    assert_empty results.reject(&:passed?), out
    assert_includes out, "1 benchmark in"
    assert_includes out, "0 regressed, 0 faster, 0 errors"
    refute_path_exists File.join(candidate, "tmp", "duel"), "nothing written"
  end

  # Benchmarks that load the library by its path, in the candidate's
  # files, run the candidate's code in the baseline's workers too, so
  # that no slowdown could fail: Duel stops, and says so.
  def test_benchmarks_that_load_the_library_by_its_path
    benchmarks = %(require_relative "../lib/sample"\n\nduel("work") { Sample.work }\n)
    base = project(File.join(tmpdir, "base"), benchmarks: benchmarks)
    candidate = project(File.join(tmpdir, "candidate"), work: 12_000, benchmarks: benchmarks)
    error = assert_raises(Duel::Failed) { compare(base, candidate) }

    assert_includes error.message, "the baseline loaded #{File.join(File.realpath(candidate), "lib", "sample.rb")}, a file of the candidate's lib/"
  end

  def test_slower_code_fails_in_every_measurement
    base = project(File.join(tmpdir, "base"), work: 3000)
    # (Twice the work, three times under a JIT: a shared machine's timings
    # swing too far to confirm less every time.)
    candidate = project(File.join(tmpdir, "candidate"), work: Duel::JIT_WARM.zero? ? 6000 : 9000)
    results, out = compare(base, candidate)
    result = results.first

    # (On JRuby, an Integer past a small few is an object, so more work
    # allocates more bytes too.)
    worse = timed_metrics + ((RUBY_ENGINE == "jruby") ? %w[allocated_bytes] : [])

    refute_predicate result, :passed?
    assert_equal worse, result.regressed, "and instructions, where they're counted"
    assert_equal Duel::Runner::CONFIRM, result.confirmations.size
    assert_includes out, "REGRESSION work: worse #{worse.join(", ")} in every measurement"
    if stackprof?
      assert_includes out, "where the extra CPU went"
      grew = result.profile.fetch("grew")

      refute_empty grew, result.profile.inspect
      assert(grew.all? { |_, own, _| own.positive? })
    else
      assert_equal({"unavailable" => Duel::Profile::UNAVAILABLE}, result.profile, "no StackProf")
    end
  end

  def test_more_allocations_fail
    skip "CRuby counts allocations" unless RUBY_ENGINE == "ruby"

    base = project(File.join(tmpdir, "base"), allocations: 1)
    candidate = project(File.join(tmpdir, "candidate"), allocations: 2)
    result, = compare(base, candidate).first

    assert_includes result.regressed, "allocations"
    counted = result.counted.fetch("allocations")

    assert_operator counted.fetch("candidate") - counted.fetch("baseline"), :>=, counted.fetch("n")
  end

  def test_a_benchmark_the_baseline_cant_run_is_skipped
    benchmarks = DEFAULT_BENCHMARKS + %(\nduel("new") { once { Sample.newer } }\n)
    base = project(File.join(tmpdir, "base"))
    candidate = project(File.join(tmpdir, "candidate"), benchmarks: benchmarks, extra: "def self.newer = 1")
    results, out = compare(base, candidate, filter: /new/)

    assert_equal ["new"], results.map(&:name)
    assert_match(/not on the baseline \(base-1: NoMethodError/, results.first.skipped)
    assert_predicate results.first, :passed?
    assert_includes out, "skipped: not on the baseline"
  end

  # Warming up (as on JRuby) runs pairs for a while, then sizes samples
  # again, and a counts-only benchmark skips all that.
  def test_warm_up_and_counts_only
    benchmarks = DEFAULT_BENCHMARKS + <<~RUBY
      duel("counts", judge: :counted) { Object.new }
      duel("process", judge: :timed) { Sample.work }
    RUBY
    base = project(File.join(tmpdir, "base"))
    candidate = project(File.join(tmpdir, "candidate"), benchmarks: benchmarks)
    # (Briefly on CRuby, to warm up at all, but a JIT's usual time on JRuby:
    # its bytes allocated fall as its JIT compiles, at different times in
    # different workers, which a fifth of a second can catch.)
    results, = compare(base, candidate, warm: Duel::JIT_WARM.zero? ? 0.2 : 1.5)
    counts = results.find { |r| r.name == "counts" }

    process = results.find { |r| r.name == "process" }
    failed = results.reject(&:passed?).map { |r| [r.name, r.error || r.regressed, r.timed, r.counted] }

    assert_empty failed, "the same code, every benchmark passed"
    assert_empty process.counted, "judge: :timed"
    assert_equal timed_metrics(cpu: :process), process.timed.keys
    assert_equal Duel::COUNTS_ONLY, counts.n
    assert_empty counts.timed
    assert_equal ALLOCATION_COUNTS, counts.counted.keys
  end
end
