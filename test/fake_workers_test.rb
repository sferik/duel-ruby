# frozen_string_literal: true

require_relative "test_helper"
require "duel/testing"
require "open3"

# Worker processes faked for a plugin's tests (Duel::Testing::FakeWorkers),
# which Duel's own tests use too.
class FakeWorkersTest < DuelTest
  cover "Duel::Testing::FakeWorkers*"
  cover "Duel::Testing#with_fake_workers"

  def workers = Duel::Testing::FakeWorkers.new

  # It loads all it needs, required on its own. (The code is a file's:
  # given with -e, its quotes wouldn't reach JRuby on Windows whole.)
  def test_required_on_its_own
    script = File.join(tmpdir, "required.rb")
    File.write(script, 'require "duel/testing/fake_workers"; print Duel::Testing::FakeWorkers.new.make("head-1", ".", ".", ".").side')
    out, err, status = Open3.capture3(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), script)

    assert_predicate status, :success?, err
    assert_equal "candidate", out
  end

  # A benchmark that one version alone defines, and what each one's
  # workers have of it.
  def test_benchmarks_of_one_version
    w = workers
    w.benchmark("both")
    w.benchmark("old", only: "baseline")
    w.benchmark("new", only: "candidate")

    assert_equal [%w[both old new], %w[both old], %w[both new]], [nil, "baseline", "candidate"].map { |side| w.benchmarks(side).keys }
    assert_equal [%w[both old], %w[both new]], %w[base-1 head-1].map { |label| w.make(label, ".", ".", ".").benchmarks.keys }
  end

  # A third runtime's worker has what the candidate's does, until a test
  # says otherwise.
  def test_a_third_runtimes_worker
    w = workers
    w.benchmark("a")
    w.per_iteration["candidate"] = 5
    w.rubies["candidate"] = "another"
    w.foreign["baseline"] << "x.rb"
    third, tenth = %w[rt03-1 rt10-2].map { |label| w.make(label, ".", ".", ".") }

    assert_equal ["runtime 3", "runtime 10"], [third, tenth].map(&:side)
    assert_equal ["another", 5, []], [third.description, third.sample("a", 1).dig("timed", "cpu"), third.foreign]
    assert_equal %w[x.rb], w.make("base-1", ".", ".", ".").foreign
    w.rubies["runtime 3"] = "its own"
    w.per_iteration["runtime 3"] = 7

    assert_equal ["its own", "another"], [third, tenth].map(&:description)
    assert_equal [7, 5], [third, tenth].map { |worker| worker.sample("a", 1).dig("timed", "cpu") }
  end

  # The memory each worker takes, where a test says.
  def test_resident_memory
    w = workers
    worker = w.make("head-1", ".", ".", ".")

    assert_nil worker.resident
    w.resident["head-1"] = 5

    assert_equal [5, nil], [worker, w.make("head-2", ".", ".", ".")].map(&:resident)
    worker.kill

    assert_equal [["head-1", "kill"]], w.log
  end

  # And what its JIT has for its code.
  def test_a_stretch
    w = workers
    w.benchmark("a")
    w.code["candidate"] = 9

    assert_equal([{"code" => 9}, {"code" => nil}], %w[head-1 base-1].map { |label| w.make(label, ".", ".", ".").request("stretch", "a", n: 1, runs: 1) })
  end

  def test_a_jits_counters
    w = workers
    w.benchmark("a")
    w.counters["candidate"] = [{"a" => 1}, {"a" => 2}]
    said = %w[head-1 base-1].map { |label| w.make(label, ".", ".", ".").request("jit", "a", n: 1, runs: 1) }

    assert_equal [{"before" => {"a" => 1}, "after" => {"a" => 2}, "iterations" => 1}, {"before" => {}, "after" => {}, "iterations" => 1}], said
  end

  # How it warms up, a window of laps at a time, each worker from the
  # start.
  def test_laps
    w = workers
    w.benchmark("a")
    w.laps["candidate"] = [[5, 4], [3], [2]]
    w.per_iteration["baseline"] = 7
    laps = ->(worker) { worker.request("laps", "a", n: 1, seconds: 0.5).fetch("laps") }
    one, another, third = %w[head-1 head-1 base-1].map { |label| w.make(label, ".", ".", ".") }

    assert_equal [[5, 4], [3], [2], [2], [5, 4]], [one, one, one, one, another].map(&laps)
    assert_equal [[7], [100_000]], [third, w.make("rt03-1", ".", ".", ".")].map(&laps)
  end

  def test_files_a_version_went_on_without
    w = workers

    assert_equal({"baseline" => {}, "candidate" => {}}, w.broken)
    w.broken["candidate"] = {"a.rb" => "why"}

    assert_equal [{}, {"a.rb" => "why"}], %w[base-1 head-1].map { |label| w.make(label, ".", ".", ".").broken }
  end

  # What every worker says it has, until a test says otherwise: CPU time
  # and allocations, peak memory and profiles, no JIT, nothing recorded,
  # and this Ruby, with nothing of its own, in each version.
  def test_defaults
    w = workers

    assert_equal [[Duel::Testing::FakeWorkers::CPU, Duel::Testing::FakeWorkers::ALLOCATIONS], true, true, nil, {}],
      [w.metrics, w.memory, w.profiler, w.jit, w.records]
    both = ->(value) { {"baseline" => value, "candidate" => value} }

    assert_equal [both.call(100_000), both.call(RUBY_DESCRIPTION), both.call({}), both.call({}), both.call([])],
      [w.per_iteration, w.rubies, w.extensions, w.twice, w.gem_dirs]
    assert_equal [[], [], {}], [w.log, w.made, w.benchmarks]
    assert_equal %w[cpu allocations], [Duel::Testing::FakeWorkers::CPU, Duel::Testing::FakeWorkers::ALLOCATIONS].map { |spec| spec.fetch("name") }
  end

  # A benchmark is as a worker's hello has it, and by default measures
  # CPU time per_iteration, two allocations and 1 KB an iteration (its
  # counts only where asked for them).
  def test_a_benchmark_by_default
    w = workers
    w.benchmark("a")
    base = w.make("base-1", "/base", "/head", "/dir")
    head = w.make("head-1", "/head", "/head", "/dir", env: {"X" => "1"})
    w.per_iteration["candidate"] = 110_000

    assert_equal({"a" => {"name" => "a", "judge" => %w[timed counted], "process" => nil, "meta" => {}, "file" => "/fake/fake_duel.rb"}}, w.benchmarks)
    assert_equal({"timed" => {"cpu" => 300_000}, "counted" => {}, "heap" => 3072, "details" => {}}, base.sample("a", 3))
    assert_equal({"timed" => {"cpu" => 330_000}, "counted" => {"allocations" => 6}, "heap" => 3072, "details" => {}},
      head.sample("a", 3, runs: 5, count: true))
    assert_equal [["base-1", "sample", "a", {n: 3, runs: 1, count: false}], ["head-1", "sample", "a", {n: 3, runs: 5, count: true}]], w.log
    assert_equal [["base-1", "a", {n: 3, runs: 1, count: false}], ["head-1", "a", {n: 3, runs: 5, count: true}]], w.requests("sample")
    assert_equal [["base-1", "/base", "/head", "/dir", {}], ["head-1", "/head", "/head", "/dir", {env: {"X" => "1"}}]], w.made
    w.benchmarks.clear

    refute_empty w.benchmarks, "a copy"
  end

  # A benchmark's own measures are its block's, given the version, the
  # iterations and the worker's label, with what else it gives (each
  # case's least, longest and total, details, and what the sample kept), and its
  # own judge, process, meta and file.
  def test_a_benchmark_of_its_own
    w = workers
    given = []
    w.benchmark("b", judge: %w[timed], meta: {"check" => {"budget" => 1}}, file: "/b_duel.rb") do |side, n, label|
      given << [side, n, label]
      {"timed" => {"cpu" => n}, "counted" => {"allocations" => 1}, "heap" => 2, "least" => {"cpu" => 1}, "longest" => {"cpu" => 3},
       "total" => {"cpu" => 5}, "details" => {"cpu" => "why"}, "meta" => {"check" => n}}
    end

    assert_equal({"timed" => {"cpu" => 4}, "least" => {"cpu" => 1}, "longest" => {"cpu" => 3}, "total" => {"cpu" => 5}, "counted" => {"allocations" => 1}, "heap" => 2,
                  "details" => {"cpu" => "why"}, "meta" => {"check" => 4}}, w.make("head-2", "/h", "/h", "/d").sample("b", 4, count: true))
    assert_equal [["candidate", 4, "head-2"]], given
    assert_equal({"name" => "b", "judge" => %w[timed], "process" => nil, "meta" => {"check" => {"budget" => 1}}, "file" => "/b_duel.rb"}, w.benchmarks.fetch("b"))
  end

  # A process benchmark's run is its block's, of one iteration, with a
  # peak of its own, or 1 MB, logged as a run of the benchmark whose
  # process it is.
  def test_a_process_benchmarks_runs
    w = workers
    process = {"command" => ["true"], "code" => nil, "runs" => nil}
    w.benchmark("p", process:) { |_, n, _| {"timed" => {"cpu" => n * 7}, "heap" => 0} }
    given = []
    w.benchmark("q", process: process.merge("code" => "1")) do |side, n, label|
      given << [side, label]
      {"timed" => {"cpu" => n}, "taken" => 5, "heap" => 0, "peak" => 9}
    end
    worker = w.make("base-1", "/b", "/h", "/d")

    assert_equal({"timed" => {"cpu" => 7}, "taken" => 7, "counted" => {}, "heap" => 0, "peak" => 1 << 20}, worker.run(process))
    assert_equal({"timed" => {"cpu" => 1}, "taken" => 5, "counted" => {}, "heap" => 0, "peak" => 9}, worker.run(process.merge("code" => "1")))
    assert_equal [["baseline", "base-1"]], given
    assert_equal [["base-1", "p", {process:}], ["base-1", "q", {process: process.merge("code" => "1")}]], w.requests("run")
    unknown = {"command" => nil}
    error = assert_raises(ArgumentError) { worker.run(unknown) }

    assert_equal "no benchmark runs #{unknown}", error.message, "as this Ruby shows a Hash"
  end

  # Each fresh worker's peak memory is the next one given for its
  # version, and its profile the one given for it. Any other request is
  # answered "ok", but only of a benchmark there is.
  def test_memory_profiles_and_the_rest
    w = workers
    w.benchmark("a")
    w.peaks("baseline", 10, 20)
    w.peaks("candidate", 30)
    w.profile("candidate", {"frames" => 1})
    base = w.make("base-1", "/b", "/h", "/d")
    head = w.make("head-1", "/h", "/h", "/d")

    assert_equal [{"peak" => 10}, {"peak" => 20}, {"peak" => nil}, {"peak" => 30}],
      [base.request("memory", "a"), base.request("memory", "a"), base.request("memory", "a"), head.request("memory", "a")]
    assert_equal({"frames" => 1}, head.request("profile", "a", n: 1))
    assert_equal({"ok" => true}, base.request("setup", "a"))
    assert_raises(KeyError) { base.request("setup", "nope") }
  end

  # A failure said for a worker's request (of one benchmark, or any)
  # raises from it, and one said for "new" from making it: a worker that
  # failed, by default.
  def test_failures
    w = workers
    w.benchmark("a")
    w.benchmark("b")
    error = w.fail("base-1", "setup", "a")

    assert_equal [Duel::Failed, "base-1: RuntimeError: oops"], [error.class, error.message]
    base = w.make("base-1", "/b", "/h", "/d")

    assert_same error, assert_raises(Duel::Failed) { base.request("setup", "a") }
    assert_equal({"ok" => true}, base.request("setup", "b"), "another benchmark's")
    assert_equal({"ok" => true}, w.make("base-2", "/b", "/h", "/d").request("setup", "a"), "another worker's")
    w.fail("base-1", "teardown", error: IOError.new("gone"))

    assert_equal "gone", assert_raises(IOError) { base.request("teardown", "b") }.message
    w.fail("head-3", "new")

    assert_raises(Duel::Failed) { w.make("head-3", "/h", "/h", "/d") }
    assert_equal %w[base-1 base-2], w.made.map(&:first)
  end

  # A worker's version is its label's, and what it has is what the
  # workers say, or its version's: a JIT, in every worker or in one
  # version's. Once stopped, it answers nothing.
  def test_a_worker
    w = workers
    w.records = {"ranks" => {}}
    w.metrics = [Duel::Testing::FakeWorkers::CPU]
    w.memory = false
    w.profiler = false
    w.rubies["baseline"] = "ruby 3.3"
    w.extensions["candidate"] = {"x.so" => "/x.so"}
    w.twice["baseline"] = {"y" => %w[a b]}
    w.foreign["baseline"] = %w[/h/lib/c.rb]
    w.gem_dirs["candidate"] = %w[/gems]
    w.benchmark("a")
    base = w.make("base-12", "/b", "/h", "/d")
    head = w.make("head-1", "/h", "/h", "/d")

    assert_equal ["base-12", "baseline", "candidate"], [base.label, base.side, head.side]
    assert_equal [w.benchmarks, {"ranks" => {}}, [Duel::Testing::FakeWorkers::CPU], false, false], [head.benchmarks, head.records, head.metrics, head.memory, head.profiler]
    assert_equal [["ruby 3.3", {}, {"y" => %w[a b]}, %w[/h/lib/c.rb], []], [RUBY_DESCRIPTION, {"x.so" => "/x.so"}, {}, [], %w[/gems]]],
      [base, head].map { |worker| [worker.description, worker.extensions, worker.twice, worker.foreign, worker.gem_dirs] }
    assert_equal [[], []], %w[base-1 head-1].map { |label| Duel::Testing::FakeWorkers.new.make(label, "/b", "/h", "/d").foreign }, "by default"
    w.jit = "YJIT"

    assert_equal %w[YJIT YJIT], [base.jit, head.jit]
    w.jit = {"candidate" => "ZJIT"}

    assert_equal [nil, "ZJIT"], [base.jit, head.jit]
    base.stop

    assert_equal [["base-12", "stop"]], w.log
    assert_equal "closed stream", assert_raises(IOError) { base.request("setup", "a") }.message
    assert_equal({"ok" => true}, head.request("setup", "a"))
  end

  # Every worker process made during the block is a fake one, and after
  # it, real ones are again: as they were before it, where a block of
  # its own made them.
  def test_with_fake_workers
    real = Duel::WorkerProcess.method(:new)
    made = Duel::Testing.with_fake_workers do |w|
      w.benchmark("a")

      assert_instance_of Duel::Testing::FakeWorkers::Worker, Duel::WorkerProcess.new("head-1", "/h", "/h", "/d", env: {})
      Duel::Testing.with_fake_workers { |inner| refute_same w, inner }
      worker = Duel::WorkerProcess.new("base-1", "/b", "/h", "/d")

      assert_equal [["head-1", {env: {}}], ["base-1", {}]], w.made.map { |made| [made.first, made.last] }, "the outer's again, after the inner"
      worker
    end

    assert_equal "base-1", made.label
    assert_equal real.unbind, Duel::WorkerProcess.method(:new).unbind
    refute Duel::WorkerProcess.singleton_class.method_defined?(:new, false), "Class#new, as it was"
  end
end
