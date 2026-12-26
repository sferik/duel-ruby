# frozen_string_literal: true

require_relative "support/end_to_end"

# Benchmarks of whole processes, and workers and benchmarks that fail: a
# worker that can't load, or takes too long to, and a benchmark that
# hangs or is broken.
class EndToEndProcessesTest < DuelTest
  include EndToEnd

  # A benchmark of a whole process: each version's own, fresh for every
  # sample, which passes against the same code. (How it decides is the
  # faster tests', with processes faked: a slower process fails there.)
  def test_a_process_benchmark
    skip "a JVM for every process: minutes of them (ProcessSampleTest runs real ones)" if RUBY_ENGINE == "jruby"

    benchmarks = %(duel_process "boot", code: 'require "sample"'\n)
    base = project(File.join(tmpdir, "base"), benchmarks: benchmarks)
    same = project(File.join(tmpdir, "same"), benchmarks: benchmarks)
    results, out = compare(base, same, processes: 1)
    result = results.first

    assert_predicate result, :passed?, out
    assert_equal [1, %w[cpu]], [result.n, result.timed.keys]
    if Duel::Native::FIDDLE
      assert_equal %w[baseline candidate], result.memory.keys
    else
      assert_nil result.memory, "no peak memory to tell"
    end
  end

  # Each version's own code, in the candidate's bundle, where the two
  # differ in version: a gemspec that requires the version from the load
  # path has the candidate's, as its lockfile does, or Bundler, whose
  # bundle is frozen on CI, would refuse to run the baseline.
  def test_a_process_benchmark_of_another_version_in_a_frozen_bundle
    base = bundled(File.join(tmpdir, "base"), "1.0.0")
    candidate = bundled(File.join(tmpdir, "candidate"), "2.0.0")
    env = {"BUNDLE_GEMFILE" => File.join(candidate, "Gemfile"), "BUNDLE_LOCKFILE" => nil, "BUNDLE_FROZEN" => "true",
           "BUNDLER_SETUP" => File.expand_path("../setup.rb", Bundler::SharedHelpers.method(:root).source_location.first)}
    [base, candidate].each do |root|
      worker = Duel::WorkerProcess.allocate
      {label: "base-1", root: root, dir: tmpdir, env: env, ruby: RbConfig.ruby, engine: RUBY_ENGINE, gems: [], timeout: 120.0}
        .each { |name, value| worker.instance_variable_set(:"@#{name}", value) }
      code = %(require "bundled"\nabort Bundled::ROOT unless Bundled::ROOT == #{File.join(root, "lib").dump})

      assert_operator worker.run({"command" => nil, "code" => code, "reported" => false}).fetch("timed").fetch("cpu"), :>, 0
    ensure
      worker&.instance_variable_get(:@runs)&.stop
    end
  end

  # A gem of +version+ in +root+, with its lockfile.
  def bundled(root, version)
    {"lib/bundled/version.rb" => "module Bundled\n  VERSION = #{version.dump}\nend\n",
     "lib/bundled.rb" => "require \"bundled/version\"\nBundled::ROOT = __dir__\n",
     "Gemfile" => "gemspec\n",
     "Gemfile.lock" => "PATH\n  remote: .\n  specs:\n    bundled (#{version})\n\nGEM\n  specs:\n\n" \
                       "PLATFORMS\n  #{Gem::Platform.local}\n  ruby\n\nDEPENDENCIES\n  bundled!\n",
     "bundled.gemspec" => <<~RUBY}.each do |path, text|
       $LOAD_PATH.push File.expand_path("lib", __dir__)
       require "bundled/version"
       Gem::Specification.new do |gem|
         gem.name = "bundled"
         gem.version = Bundled::VERSION
         gem.summary = "A gem"
         gem.authors = ["Its author"]
       end
     RUBY
      FileUtils.mkdir_p(File.dirname(File.join(root, path)))
      File.write(File.join(root, path), text)
    end
    File.realpath(root)
  end

  # One that reports its own CPU time is judged on that alone: work it
  # doesn't measure (its VM's start, say) isn't timed, and its peak
  # memory isn't judged.
  def test_a_process_benchmark_that_reports_its_cpu_time
    skip "a JVM for every process: minutes of them (ProcessSampleTest runs real ones)" if RUBY_ENGINE == "jruby"

    benchmarks = %(duel_process "vm", code: 'require "sample"; File.write(ENV.fetch("DUEL_CPU_FILE"), Sample::NS.to_s)', reported: true\n)
    # (A start that takes a tenth of a second of CPU time, as it's loaded.)
    boot = "t = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)\n" \
      "nil while Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t < 0.1"
    base = project(File.join(tmpdir, "base"), benchmarks: benchmarks, extra: "NS = 1_000_000")
    booting = project(File.join(tmpdir, "booting"), benchmarks: benchmarks, extra: "NS = 1_000_000\n#{boot}")
    slower = project(File.join(tmpdir, "slower"), benchmarks: benchmarks, extra: "NS = 3_000_000")
    results, out = compare(base, booting, processes: 1)
    result = results.first

    assert_predicate result, :passed?, out
    assert_equal [1, %w[cpu]], [result.n, result.timed.keys]
    assert_nil result.memory, "no peak memory judged"
    results, out = compare(base, slower, processes: 1)

    assert_equal %w[cpu], results.first.regressed, out
  end

  def test_a_worker_that_cant_load_fails_the_lane
    base = project(File.join(tmpdir, "base"))
    candidate = project(File.join(tmpdir, "candidate"), benchmarks: "raise 'broken file'")
    error = nil
    config = Duel::Config.new(candidate)
    run = settings(candidate_dir: candidate)
    _, err = capture_subprocess_io do
      error = assert_raises(Duel::Failed) { Duel::Lane.new(config, run, unprepared(config, run, base)) }
    end

    assert_equal "base-1 worker exited while loading", error.message
    assert_includes err, "broken file", "the worker's error is shown"
    assert_empty Dir.glob("/tmp/duel*/base-1.sock"), "its directory is cleaned up"
  end

  # A benchmark that hangs is an error after the timeout, not the end of
  # the run: its workers are killed, and the next benchmark gets new ones.
  def test_a_benchmark_that_hangs_is_an_error
    hangs = DEFAULT_BENCHMARKS + %(\nduel("hangs") { sleep }\n)
    base = project(File.join(tmpdir, "base"))
    candidate = project(File.join(tmpdir, "candidate"), benchmarks: hangs)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    # Long enough for the work benchmark's every answer: JRuby's and
    # TruffleRuby's are slow until their JIT compilers have warmed up.
    timeout, most = (RUBY_ENGINE == "ruby") ? [1.0, 60] : [30.0, 150]
    # A worker loads with the default timeout, and is given the short one
    # once it has said hello: on a busy machine, loading Ruby can take
    # more than a second, and the hang is a benchmark's, not a load's.
    loading = Duel::WorkerProcess.method(:new)
    loaded = lambda do |*args, **options|
      loading.call(*args, **options, timeout: Duel::TIMEOUT).tap { |worker| worker.instance_variable_set(:@timeout, timeout) }
    end
    results, out = stub(Duel::WorkerProcess, :new, loaded) { compare(base, candidate, timeout: timeout, filter: /hangs|work/) }
    hung = results.find { |r| r.name == "hangs" }

    assert_equal "Duel::Failed: head-1 worker didn't answer within #{timeout}s (killed: a benchmark that hangs?)", hung.error
    assert_predicate results.find { |r| r.name == "work" }, :passed?
    assert_includes out, "ERROR hangs"
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, most
  end

  def test_a_worker_that_takes_too_long_to_load
    base = project(File.join(tmpdir, "base"))
    candidate = project(File.join(tmpdir, "candidate"), benchmarks: "sleep")
    config = Duel::Config.new(candidate)
    run = settings(candidate_dir: candidate, timeout: 0.5)
    error = assert_raises(Duel::Failed) { Duel::Lane.new(config, run, unprepared(config, run, base)) }

    assert_equal "base-1 worker didn't load within 0.5s (killed: a benchmark that hangs?)", error.message
  end

  def test_a_broken_benchmark_is_an_error
    broken = DEFAULT_BENCHMARKS + %(\nduel("broken") { raise "oops" }\n)
    base = project(File.join(tmpdir, "base"))
    candidate = project(File.join(tmpdir, "candidate"), benchmarks: broken)
    results, out = compare(base, candidate)
    broken_result = results.find { |r| r.name == "broken" }

    assert_match(/head-1: RuntimeError: oops/, broken_result.error)
    refute_predicate broken_result, :passed?
    assert_predicate results.find { |r| r.name == "work" }, :passed?, "a new lane for the next one"
    assert_includes out, "ERROR broken"
  end
end
