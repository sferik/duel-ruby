# frozen_string_literal: true

require_relative "test_helper"

# What a config file's hooks ran with (see test_main_reads_a_config_file).
module ConfigProbe
  class << self
    attr_accessor :loaded, :supported, :worker, :stopped, :ended
  end
end

class WorkerTest < DuelTest
  cover "Duel::Worker*"

  class Calls < Duel::Metric
    class << self
      attr_accessor :calls, :n
    end
    self.calls = 0

    def start_sample(sample) = (@started = Calls.calls) && (Calls.n = sample.n)

    def stop_sample = Calls.calls - @started

    def details = "#{Calls.calls - @started} calls"
  end

  class Unavailable < Duel::Metric
    def self.available? = false
  end

  def test_hello_lists_benchmarks_and_metrics
    duel("a", judge: :counted) { 1 }
    hello = Duel::Worker.new([Calls, Unavailable]).hello

    assert_equal [{"name" => "a", "judge" => %w[counted], "process" => nil, "meta" => {}}], hello.fetch("benchmarks")
    # (On JRuby on Windows, its bytes innermost: see Worker::BUILT_IN.)
    innermost = Duel::Platform::JRUBY_ON_WINDOWS ? %w[cpu] + ALLOCATION_COUNTS : ALLOCATION_COUNTS + %w[cpu]
    names = %w[calls] + (INSTRUCTIONS ? %w[instructions] : []) + innermost

    assert_equal names, hello.fetch("metrics").map { |m| m.fetch("name") }, "plugins outermost, CPU innermost"
    assert_equal RUBY_DESCRIPTION, hello.fetch("ruby")
  end

  # Config#measure: a measure's settings changed, or it left out (and a
  # metric whose measures all are, not made at all).
  def test_measures_changed_and_skipped
    specs = Duel::Worker.new([Calls], {"calls" => {per_iteration: 3}, "cpu" => {limit: 1.05}}).hello.fetch("metrics")

    assert_equal [3, 1.05], [specs.first.fetch("per_iteration"), specs.find { |spec| spec.fetch("name") == "cpu" }.fetch("limit")]
    made = 0
    counted = Class.new(Calls) do
      def self.metric_name = "calls"

      define_method(:initialize) { made += 1 }
    end
    hello = Duel::Worker.new([counted], {"calls" => {skip: true}}).hello

    refute_includes hello.fetch("metrics").map { |m| m.fetch("name") }, "calls"
    assert_equal 0, made
  end

  class Pair < Duel::Metric
    def self.measures = {"rows" => {}, "pages" => {}}
  end

  # A metric with a measure skipped, and one not: it's made, with only
  # the other.
  def test_one_of_a_metrics_measures_skipped
    names = Duel::Worker.new([Pair], {"rows" => {skip: true}, "pages" => {skip: false}}).hello.fetch("metrics").map { |m| m.fetch("name") }

    assert_includes names, "pages"
    refute_includes names, "rows"
  end

  # Each metric gets its settings, with the config's changes. A metric's
  # own setting there isn't fails.
  def test_metrics_see_their_settings
    metrics, = Duel::Worker.made([Calls], {"calls" => {per_sample: 32}})

    assert_equal [32, :counted], metrics.first.settings.fetch("calls").values_at(:per_sample, :kind), "resolved: the rest as by default"
    typo = Class.new(Calls) { def self.measures = {"calls" => {alowance: 1}} }
    error = assert_raises(Duel::Error) { Duel::Worker.made([typo], {}) }

    assert_match(/\Acalls: no setting alowance/, error.message)
  end

  def test_measures_must_be_known_and_measured_once
    error = assert_raises(Duel::Error) { Duel::Worker.new([Calls], {"nope" => {limit: 2}, "nor" => {}}) }

    assert_equal "no metric measures nope, nor (c.measure)", error.message
    error = assert_raises(Duel::Error) { Duel::Worker.new([Calls, Pair, Class.new(Calls) { def self.metric_name = "calls" }, Pair]) }

    assert_equal "more than one metric measures calls, rows, pages", error.message
    Duel::Worker.new([Unavailable], {"unavailable" => {limit: 2}}) # (known, though not here)
  end

  def test_hello_tells_whether_memory_and_profiles_can_be_measured
    worker = Duel::Worker.new
    hello = stub(Duel::Native::Memory, :used, -> { 1 }) do
      stub(Duel::Worker, :profiler?, -> { true }) { stub(Duel::Worker, :jit, -> { "zjit" }) { worker.hello } }
    end

    assert_equal [true, true, "zjit"], hello.values_at("memory", "profiler", "jit")
    hello = stub(Duel::Native::Memory, :used, -> {}) do
      stub(Duel::Worker, :profiler?, -> { false }) { stub(Duel::Worker, :jit, -> {}) { worker.hello } }
    end

    assert_equal [false, false, nil], hello.values_at("memory", "profiler", "jit")
  end

  # The native extensions loaded, by feature (from the directory on the
  # load path they were found in, or by name), at their real paths: what
  # the runner checks each version's are its own by.
  def test_extensions
    skip_links_on_jruby_on_windows

    dlext = RbConfig::CONFIG["DLEXT"]
    lib = FileUtils.mkdir_p(File.join(tmpdir, "real", "lib", "my_gem")).first.then { |dir| File.dirname(dir) }
    File.symlink(File.join(tmpdir, "real"), File.join(tmpdir, "linked"))
    linked = File.join(tmpdir, "linked", "lib")
    elsewhere = short_tmpdir
    built = [File.join(linked, "my_gem", "ext.#{dlext}"), File.join(elsewhere, "other.#{dlext}"), File.join(lib, "plain.rb"),
      File.join(lib, "not.#{dlext}.rb")].each { |path| File.write(path, "") }
    features = ["enumerator.#{dlext}", *built]
    extensions = Duel::Worker.extensions(features, [tmpdir, File.join(tmpdir, "linked", "x", "..", "lib"), "/nowhere", File.join(tmpdir, "linked")])

    assert_equal({"my_gem/ext.#{dlext}" => File.join(File.realpath(lib), "my_gem", "ext.#{dlext}"),
                  "other.#{dlext}" => File.realpath(File.join(elsewhere, "other.#{dlext}"))}, extensions)
    by_path = File.join(File.realpath(lib), "my_gem", "ext.#{dlext}")

    assert_equal({"my_gem/ext.#{dlext}" => by_path}, Duel::Worker.extensions([by_path], ["/nowhere", linked]),
      "one loaded by its real path, from a load path through a link")
    hello = Duel::Worker.new.hello

    assert_equal Duel::Worker.extensions($LOADED_FEATURES, $LOAD_PATH), Duel::Worker.extensions, "this process's"
    assert_equal Duel::Worker.extensions, hello.fetch("extensions")
  end

  # A candidate's lib/ reached through a link has its files by the real
  # path, where they were required relative to a file, and by the link's
  # where they weren't.
  def test_foreign_by_a_link
    skip_links_on_jruby_on_windows
    real = FileUtils.mkdir_p(File.join(tmpdir, "real", "lib")).first
    File.symlink(File.join(tmpdir, "real"), File.join(tmpdir, "alias"))
    as_required = File.join(File.realpath(real), "e.rb")
    as_linked = File.join(tmpdir, "alias", "lib", "e.rb")

    assert_equal [as_required, as_linked], Duel::Worker.foreign([as_required, as_linked], File.join(tmpdir, "alias", "lib"))
  end

  # A baseline worker says which Ruby files of the candidate's lib/ it
  # loaded, once its version had: the candidate's files of benchmarks,
  # which every worker loads, load it by its path. The candidate's own
  # says none, even where its root is given by a relative path.
  def test_main_says_what_it_loaded_of_the_candidates
    candidate, base = %w[candidate base].map { |name| project(File.join(tmpdir, name), benchmarks: nil) }
    [candidate, base].each { |root| File.write(File.join(root, "lib", "by_name.rb"), "") }
    File.write(File.join(candidate, "lib", "by_path.rb"), "")
    FileUtils.mkdir_p(File.join(candidate, "duel"))
    File.write(File.join(candidate, "duel", "helper.rb"), "")
    File.write(File.join(candidate, "duel", "by_path_duel.rb"), %(require "by_name"\nrequire_relative "helper"\nrequire_relative "../lib/by_path"\n\nduel("work") { 1 }\n))
    hello = lambda do |version, root|
      server, control = Duel::Control.listen(File.join(short_tmpdir, "c.sock"), unix: Duel::Control::UNIX)
      worker = Thread.new { Duel::Worker.main(version, root, control) }
      socket = ready(server, worker).accept
      Duel::Message.read(ready(socket, worker)).tap do
        socket.close
        worker.join(5)
      end
    end
    loaded = File.realpath(File.join(candidate, "lib", "by_path.rb"))

    assert_equal [loaded], hello.call(base, candidate).fetch("foreign").map { |path| File.realpath(path) }
    $LOADED_FEATURES.delete_if { |feature| feature.end_with?("by_path.rb", "by_name.rb", "helper.rb") }
    Duel.benchmarks.clear

    Dir.chdir(File.dirname(candidate)) do
      assert_empty hello.call(File.realpath(candidate), "candidate").fetch("foreign")
    end
  ensure
    $LOADED_FEATURES.delete_if { |feature| feature.end_with?("by_path.rb", "by_name.rb", "helper.rb") }
    [base, candidate].each { |root| $LOAD_PATH.delete(File.join(root, "lib")) }
  end

  # Of the native extensions, those loaded from more than one file, in
  # the order they loaded: a version's own over the candidate's, say.
  def test_twice
    dlext = RbConfig::CONFIG["DLEXT"]
    candidate, base = %w[candidate base].map { |name| FileUtils.mkdir_p(File.join(tmpdir, name, "lib", "my_gem")).first }
    paths = [candidate, base].map { |dir| File.join(dir, "ext.#{dlext}").tap { |path| File.write(path, "") } }
    once = File.join(base, "once.#{dlext}").tap { |path| File.write(path, "") }
    load_path = [File.dirname(candidate), File.dirname(base)]

    assert_equal({"my_gem/ext.#{dlext}" => paths.map { |path| File.realpath(path) }},
      Duel::Worker.twice([paths.first, once, paths.last, paths.first], load_path))
    assert_empty Duel::Worker.twice([paths.first, once], load_path)
    assert_equal Duel::Worker.twice([paths.first, *$LOADED_FEATURES]), Duel::Worker.new(before: [paths.first]).hello.fetch("twice"),
      "this process's, with what was loaded before the version"
  end

  # Of what was loaded, a baseline worker's Ruby files from the
  # candidate's lib/: the candidate's code, which ran in place of its own.
  # A candidate's, which has no candidate_lib, has none.
  def test_foreign
    lib = File.join(tmpdir, "candidate", "lib")
    files = [File.join(lib, "a.rb"), File.join(lib, "b", "c.rb")]
    others = [File.join(lib, "ext.#{RbConfig::CONFIG["DLEXT"]}"), File.join(tmpdir, "candidate", "libs", "d.rb"), File.join(tmpdir, "base", "lib", "a.rb"), "a.rb"]

    assert_equal files, Duel::Worker.foreign([*others, *files], lib)
    assert_empty Duel::Worker.foreign([*others, *files], nil)
    assert_empty Duel::Worker.foreign(files, File.join(tmpdir, "nowhere", "lib")), "a lib/ that isn't there"
    $LOADED_FEATURES.push(*files)

    assert_equal files - [files.last], Duel::Worker.new(before: [files.last], candidate_lib: lib).hello.fetch("foreign")
    assert_empty Duel::Worker.new(before: files, candidate_lib: lib).hello.fetch("foreign"), "what was loaded before the version isn't"
    assert_empty Duel::Worker.new(before: [], candidate_lib: nil).hello.fetch("foreign")
  ensure
    files&.each { |file| $LOADED_FEATURES.delete(file) }
  end

  # What was loaded twice is named from the candidate's lib/ too, which
  # may not be on a baseline worker's load path, where a directory above
  # it is: its extension is still the one the version's own is.
  def test_twice_names_the_candidates_from_its_lib
    dlext = RbConfig::CONFIG["DLEXT"]
    candidate, base = %w[candidate base].map { |name| FileUtils.mkdir_p(File.join(tmpdir, name, "lib")).first }
    paths = [candidate, base].map { |dir| File.join(dir, "ext.#{dlext}").tap { |path| File.write(path, "") } }
    load_path = [base, tmpdir]

    assert_equal [*load_path, candidate], Duel::Worker.named_from(load_path, File.dirname(candidate))
    assert_equal({"ext.#{dlext}" => paths.map { |path| File.realpath(path) }}, Duel::Worker.twice(paths, [*load_path, candidate]))
    assert_equal [*$LOAD_PATH, File.join(Duel.config.root, "lib")], Duel::Worker.named_from, "this process's"
  end

  # The directories gems are installed in (that are there), at their
  # real paths, each once: what the runner tells an installed gem's
  # extension from a build by.
  def test_gem_dirs
    skip_links_on_jruby_on_windows

    real = FileUtils.mkdir_p(File.join(tmpdir, "vendor", "bundle", "ruby", "4.0.0")).first
    File.symlink(File.join(tmpdir, "vendor"), File.join(tmpdir, "linked"))
    File.write(File.join(tmpdir, "file"), "")
    dirs = [File.join(tmpdir, "linked", "bundle", "ruby", "4.0.0"), "/nowhere", File.join(tmpdir, "file"), real]

    assert_equal [File.join(File.realpath(real), "")], Duel::Worker.gem_dirs(dirs)
    assert_equal Duel::Worker.gem_dirs(Gem.path), Duel::Worker.gem_dirs, "this process's"
    assert_equal Duel::Worker.gem_dirs, Duel::Worker.new.hello.fetch("gem_dirs")
  end

  # Setting a benchmark up runs its setup hooks, then the benchmark once
  # (one iteration, nothing measured, with its once blocks), to see it
  # runs.
  def test_setup_runs_the_benchmark_once
    runs = []
    Duel.file_hooks[__FILE__][:setup] << -> { @prepared = true }
    duel("a") do |n|
      once { runs << :setup }
      runs << [n, @prepared]
    end
    Duel::Worker.new.handle("op" => "setup", "name" => "a")

    assert_equal [:setup, [1, true]], runs
  end

  # What a sample keeps (Context#sample_meta) is its runs', the last's
  # where they keep the same key: none of its trial's.
  def test_what_a_sample_keeps
    runs = 0
    duel("a") { sample_meta("check", runs += 1) && (sample_meta("first", runs) if runs == 2) }
    worker = Duel::Worker.new([Calls])
    worker.handle("op" => "setup", "name" => "a")

    assert_equal({"check" => 4, "first" => 2}, worker.handle("op" => "sample", "name" => "a", "n" => 1, "runs" => 3).fetch("meta"), "a trial, then 3 runs")
    assert_equal({"check" => 5}, worker.handle("op" => "sample", "name" => "a", "n" => 1).fetch("meta"))
  end

  # A sample that keeps nothing sends no meta, nor does a rank's mean of
  # cases that kept none.
  def test_a_sample_that_keeps_nothing
    duel("a") { nil }
    worker = Duel::Worker.new([Calls])
    worker.handle("op" => "setup", "name" => "a")

    refute worker.handle("op" => "sample", "name" => "a", "n" => 1).key?("meta")
    refute Duel::Worker.mean_of([{"timed" => {"t" => 1}, "counted" => {}, "heap" => 1, "details" => {}}], %w[1]).key?("meta")
  end

  def test_setup_sample_and_teardown
    torn = []
    duel("a") { Calls.calls += 1 }
    Duel.file_hooks[__FILE__][:teardown] << -> { torn << :done }
    worker = Duel::Worker.new([Calls])

    assert_equal({"ok" => true}, worker.handle("op" => "setup", "name" => "a"))
    reply = worker.handle("op" => "sample", "name" => "a", "n" => 7, "runs" => 3, "count" => true)

    assert_equal timed_metrics.sort, reply.fetch("timed").keys.sort
    assert_equal 7, reply.fetch("counted").fetch("calls")
    assert_equal({"calls" => "7 calls"}, reply.fetch("details"), "what metrics said of it")
    assert_equal 7, Calls.n, "a sample of n"
    assert_equal({"ok" => true}, worker.handle("op" => "teardown", "name" => "a"))
    assert_equal [:done], torn
    assert_equal({"ok" => true}, worker.handle("op" => "teardown", "name" => "a"), "twice is harmless")
  end

  def test_a_sample_reports_each_timed_metrics_least
    times = [5, 3, 9, 8]
    fake = Class.new(Duel::Metric) do
      def self.measures = {"fake" => {kind: :timed}}

      define_method(:stop_sample) { times.shift }
    end
    duel("a") { 1 }
    worker = Duel::Worker.new([fake])
    worker.handle("op" => "setup", "name" => "a")
    reply = worker.handle("op" => "sample", "name" => "a", "n" => 1, "runs" => 3)

    assert_equal 3, reply.fetch("timed").fetch("fake")
    assert_empty reply.fetch("counted")
    assert_kind_of Integer, reply.fetch("heap")
    assert_equal 8, worker.handle("op" => "sample", "name" => "a", "n" => 1).fetch("timed").fetch("fake"), "one run by default"
  end

  # A rank's pair with cases: each sample runs every case, and reports
  # each timed metric's geometric mean (a 0 as the least case), and the
  # counts and heap of them all.
  def test_a_sample_of_every_case
    times = [100, 400, 0, 1]
    fake = Class.new(Duel::Metric) do
      def self.measures = {"fake" => {kind: :timed}}

      define_method(:stop_sample) { times.shift }
      define_method(:details) { "#{times.size} left" }
    end
    inputs = []
    Duel.benchmarks["r: a before b"] = Duel::Definition.new("r: a before b", %i[timed], __FILE__, proc { |_, input| (inputs << input) && (Calls.calls += 1) }, {},
      nil, {}, :a, {"small" => "x", "large" => "y"}, :thread, true)
    worker = Duel::Worker.new([fake, Calls])
    worker.handle("op" => "setup", "name" => "r: a before b")
    inputs.clear
    reply = worker.handle("op" => "sample", "name" => "r: a before b", "n" => 2, "runs" => 1, "count" => true)

    assert_equal %w[x x y y], inputs
    assert_equal 200, reply.fetch("timed").fetch("fake"), "the geometric mean of 100 and 400"
    assert_equal 4, reply.fetch("counted").fetch("calls"), "of every case"
    assert_equal({"fake" => "small: 3 left / large: 2 left", "calls" => "small: 2 calls / large: 2 calls"}, reply.fetch("details"), "what was said of each case, by its name")
    assert_equal 1, worker.handle("op" => "sample", "name" => "r: a before b", "n" => 1).fetch("timed").fetch("fake"), "0 as the least case, 1"
    assert_equal({"timed" => {"t" => 3}, "least" => {"t" => 2}, "longest" => {"t" => 5}, "total" => {"t" => 7}, "counted" => {"c" => 5}, "heap" => 4,
                  "details" => {"d" => "small: 1 / large: 2", "e" => "large: 3"}, "meta" => {"k" => 2, "first" => 1}},
      Duel::Worker.mean_of([{"timed" => {"t" => 2}, "counted" => {"c" => 2}, "heap" => 4, "details" => {"d" => "1"}, "meta" => {"k" => 1, "first" => 1}},
        {"timed" => {"t" => 5}, "counted" => {"c" => 3}, "heap" => 3, "details" => {"d" => "2", "e" => "3"}, "meta" => {"k" => 2}}], %w[small large]),
      "the heap of the case that allocates the most, as each case runs on its own, and what was said of each case, by its name")
    assert_equal([{"t" => 2}, {"t" => 5}, 3], Duel::Worker.mean_of([{"timed" => {"t" => 5}, "counted" => {}, "heap" => 1, "details" => {}, "meta" => {}},
      {"timed" => {"t" => 2}, "counted" => {}, "heap" => 3, "details" => {}, "meta" => {}},
      {"timed" => {"t" => 3}, "counted" => {}, "heap" => 2, "details" => {}, "meta" => {}}], %w[1 2 3]).values_at("least", "longest", "heap"),
      "the quickest case, the slowest and the heap that's the most, wherever they are")
  end

  # A case's value that isn't positive counts as the least positive one,
  # in the metric's own units, not as 1, which can be a lot of a Float's.
  # Where none is positive, the mean is 0.
  def test_a_geometric_mean_with_a_case_of_0
    assert_in_delta Math.cbrt(0.2 * 0.2 * 0.3), Duel::Worker.geometric_mean([0.0, 0.2, 0.3])
    assert_equal 159, Duel::Worker.geometric_mean([0, 100, 400]), "the cube root of 100 * 100 * 400"
    assert_equal [Integer, Float], [Duel::Worker.geometric_mean([0, 0]), Duel::Worker.geometric_mean([0.0, -1.0])].map(&:class)
    assert_equal [0, 0.0], [Duel::Worker.geometric_mean([0, 0]), Duel::Worker.geometric_mean([0.0, -1.0])]
    assert_equal 4, Duel::Worker.geometric_mean([2, 8])
    assert_equal 159, Duel::Worker.geometric_mean([400, 0, 100]), "the least positive, not the first"
    assert_equal [2.0, 0.0], [Duel::Worker.geometric_mean([1, 4.0]), Duel::Worker.geometric_mean([0, 0.0])], "a Float where any is"
    assert_equal [Float, Float], [Duel::Worker.geometric_mean([1, 4.0]), Duel::Worker.geometric_mean([0, 0.0])].map(&:class)
  end

  # A timed metric that isn't counted in Integers keeps its fractions in
  # a rank's mean of cases.
  def test_a_mean_of_fractions
    each = [{"timed" => {"t" => 0.25}, "counted" => {}, "heap" => 1, "details" => {}}, {"timed" => {"t" => 1.0}, "counted" => {}, "heap" => 1, "details" => {}}]

    assert_in_delta 0.5, Duel::Worker.mean_of(each, %w[1 2]).fetch("timed").fetch("t")
  end

  def test_errors_are_answered
    duel("bad") { raise "oops" }
    worker = Duel::Worker.new
    reply = worker.handle("op" => "setup", "name" => "bad")

    assert_equal "RuntimeError: oops", reply.fetch("error")
    assert_equal 5, reply.fetch("backtrace").size, "where it went wrong, no more"
    assert_match(/worker_test\.rb/, reply.fetch("backtrace").first)
    assert_equal "KeyError: key not found: \"nope\"", worker.handle("op" => "setup", "name" => "nope").fetch("error")
    unknown = {"op" => "dance", "name" => "x"}

    assert_equal "ArgumentError: unknown request #{unknown.inspect}", worker.handle(unknown).fetch("error")
    assert_equal "KeyError: key not found: \"\\xE9\"", worker.handle("op" => "setup", "name" => "\xE9").fetch("error")
  end

  # Nothing a version could be: in json's own repository, a json of
  # Duel's would be the candidate's, loaded into every baseline worker
  # ahead of the baseline's (and likewise etc, fiddle and open3 in theirs).
  GEMS = %w[json etc fiddle open3].freeze

  def test_loads_no_gem_a_version_could_be_before_the_version
    loaded = IO.popen([RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-r", "duel/worker", "-e", "puts $LOADED_FEATURES"],
      &:read).lines(chomp: true)

    assert_empty loaded.grep(%r{/(#{GEMS.join("|")})(\.rb|\.#{RbConfig::CONFIG["DLEXT"]}|/)})
  end

  # The worker's main loop, in this process, over a real socket.
  def test_main_loads_a_version_and_answers_over_the_socket
    root = project(File.join(tmpdir, "version"))
    File.write(File.join(root, "duel", "duel_helper.rb"), "ConfigProbe.supported = true\n")
    File.write(File.join(root, "duel", "probe_duel.rb"), %(require_relative "duel_helper"\n))
    server, control = Duel::Control.listen(File.join(short_tmpdir, "c.sock"), unix: Duel::Control::UNIX)
    collections = []
    collect = GC.method(:start)
    worker = stub(GC, :start, ->(**options) { (collections << options) && collect.call(**options) }) do
      Thread.new { Duel::Worker.main(File.join(root, "..", "version"), root, control) }.tap { |thread| server = ready(server, thread).accept }
    end
    hello = Duel::Message.read(ready(server, worker))

    assert_equal ["work"], hello.fetch("benchmarks").map { |b| b.fetch("name") }
    assert_equal({}, hello.fetch("records"))
    Duel::Message.write(server, {"op" => "setup", "name" => "work"})

    assert_equal({"ok" => true}, Duel::Message.read(server))
    server.close
    worker.join(5)

    refute_predicate worker, :alive?
    assert_equal File.join(root, "lib"), $LOAD_PATH.first, "the version's lib/, first"
    assert_equal root, Duel.config.root, "the conventions, from the candidate's root"
    assert ConfigProbe.supported, "a helper the benchmarks require"
    assert_includes collections, {}, "a full collection before it begins"
  ensure
    ConfigProbe.supported = nil
    $LOAD_PATH.delete(File.join(root, "lib"))
  end

  # It leaves out the benchmarks that such a file defined before it
  # raised, as they may lack its setup, but not what others did.
  def test_what_a_file_it_cant_load_defined
    TOPLEVEL_BINDING.receiver.extend(Duel::DSL)
    names = %w[first half last]
    files = names.zip(["", "\nraise 'oops'", ""]).map do |name, after|
      File.join(tmpdir, "duel", "#{name}.rb").tap do |path|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, "duel('#{name}') { 1 }#{after}")
      end
    end
    Duel::Worker.load_files(files, tmpdir, partial: true)

    assert_equal %w[first last], Duel.benchmarks.keys & names
  ensure
    names.each { |name| Duel.benchmarks.delete(name) }
  end

  # A worker that's to go on without the files it can't load says which
  # they were, and any other fails.
  def test_files_it_cant_load
    files = {"good" => "ConfigProbe.loaded = true", "missing" => 'require "no_such_file"', "raises" => 'raise "one\ntwo"', "syntax" => "def ("}.map do |name, code|
      File.join(tmpdir, "duel", "#{name}.rb").tap do |path|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, code)
      end
    end
    broken = Duel::Worker.load_files(files.rotate, tmpdir, partial: true)

    assert ConfigProbe.loaded, "what comes after one that can't load"
    assert_equal %w[duel/missing.rb duel/raises.rb duel/syntax.rb], broken.keys
    assert_match(/\ALoadError: .*no_such_file/, broken.fetch("duel/missing.rb"))
    assert_equal "RuntimeError: one", broken.fetch("duel/raises.rb")
    assert_match(/\ASyntaxError: /, broken.fetch("duel/syntax.rb"))
    assert_raises(LoadError) { Duel::Worker.load_files(files, tmpdir) }
    assert_equal broken, with_env("DUEL_PARTIAL" => "1") { Duel::Worker.load_files(files, tmpdir) }
    assert_empty Duel::Worker.load_files(files.first(1), tmpdir)
    assert_equal [{}, broken], [Duel::Worker.new, Duel::Worker.new(broken: broken)].map { |worker| worker.hello.fetch("broken") }
  ensure
    ConfigProbe.loaded = nil
  end

  # Nor is one that exits, or recurses for ever, the end of the worker,
  # and why is text that a report can have.
  def test_files_that_exit
    files = {"abort" => "abort 'no'", "exit" => "exit", "memory" => "raise NoMemoryError, 'no more'", "stack" => "def self.deep = deep + 1\ndeep",
             "bytes" => 'raise "caf\\xE9"'}.map do |name, code|
      File.join(tmpdir, "#{name}.rb").tap { |path| File.write(path, code) }
    end
    broken = nil
    _, err = capture_subprocess_io { broken = Duel::Worker.load_files(files, tmpdir, partial: true) }

    assert_equal "no\n", err
    assert_equal ["SystemExit: no", "SystemExit: exit", "NoMemoryError: no more", "RuntimeError: caf\uFFFD"],
      broken.fetch_values("abort.rb", "exit.rb", "memory.rb", "bytes.rb")
    assert_match(/\A(SystemStackError|Java::JavaLang::StackOverflowError): /, broken.fetch("stack.rb"))
    assert_raises(SystemExit) { Duel::Worker.load_files([files.fetch(1)], tmpdir, partial: false) }
    File.write(files.first, "raise Interrupt")

    assert_raises(Interrupt) { Duel::Worker.load_files(files.first(1), tmpdir, partial: true) }
  end

  def test_main_goes_on_without_a_file
    root = project(File.join(tmpdir, "version"))
    File.write(File.join(root, "duel", "a_duel.rb"), 'raise "oops"')
    server, control = Duel::Control.listen(File.join(short_tmpdir, "c.sock"), unix: Duel::Control::UNIX)
    with_env("DUEL_PARTIAL" => "1") do
      worker = Thread.new { Duel::Worker.main(root, root, control) }
      server = ready(server, worker).accept
      hello = Duel::Message.read(ready(server, worker))

      assert_equal [["work"], {"duel/a_duel.rb" => "RuntimeError: oops"}], [hello.fetch("benchmarks").map { |b| b.fetch("name") }, hello.fetch("broken")]
      server.close
      worker.join(5)
    end
  ensure
    $LOAD_PATH.delete(File.join(root, "lib"))
  end

  # Each of the worker's copies of its version's native extensions (see
  # Lane.copy_native) is the file it's a copy of, for the runner's check
  # that each version loaded its own builds.
  def test_extensions_from_copies
    dlext = RbConfig::CONFIG["DLEXT"]
    lib, copies = %w[lib copies].map { |name| FileUtils.mkdir_p(File.join(tmpdir, name, "my_gem")).first.then { |dir| File.dirname(dir) } }
    [lib, copies].each { |dir| File.write(File.join(dir, "my_gem", "ext.#{dlext}"), "") }
    elsewhere = File.join(tmpdir, "other.#{dlext}").tap { |path| File.write(path, "") }
    features = [File.join(copies, "my_gem", "ext.#{dlext}"), elsewhere]
    from = {File.join(File.realpath(copies), "") => lib}

    assert_equal({"my_gem/ext.#{dlext}" => File.realpath(File.join(lib, "my_gem", "ext.#{dlext}")), "other.#{dlext}" => File.realpath(elsewhere)},
      Duel::Worker.extensions(features, [copies, lib], from))
    assert_empty Duel::Worker.twice([*features, File.join(lib, "my_gem", "ext.#{dlext}")], [copies, lib], from), "a copy and its file: one"
    assert_empty Duel::Worker.copies, "none in this process"
  end

  # A worker given copies of its version's native extensions (in
  # Config::NATIVE_COPIES) loads them before its lib/, and says it loaded
  # the files they're copies of.
  def test_main_loads_its_copies
    dlext = RbConfig::CONFIG["DLEXT"]
    candidate = project(File.join(tmpdir, "candidate"))
    base = project(File.join(tmpdir, "base"))
    copies = FileUtils.mkdir_p(File.join(short_tmpdir, "base-1.native")).first
    [base, candidate].each { |root| File.write(File.join(root, "copied.gemspec"), "") }
    [File.join(base, "lib"), copies].each { |dir| File.write(File.join(dir, "copied.#{dlext}"), "") }
    # (What requiring it would leave: the first on the load path that has it.)
    File.write(File.join(base, "lib", "copied.rb"), <<~RUBY)
      $LOADED_FEATURES << File.join($LOAD_PATH.find { |dir| File.exist?(File.join(dir, "copied.#{dlext}")) }, "copied.#{dlext}")
    RUBY
    ENV[Duel::Config::NATIVE_COPIES] = copies
    server, control = Duel::Control.listen(File.join(short_tmpdir, "c.sock"), unix: Duel::Control::UNIX)
    worker = Thread.new { Duel::Worker.main(base, candidate, control) }
    socket = ready(server, worker).accept
    hello = Duel::Message.read(ready(socket, worker))
    socket.close
    worker.join(5)

    assert_includes $LOADED_FEATURES, File.join(copies, "copied.#{dlext}"), "its copy loaded"
    assert_equal File.realpath(File.join(base, "lib", "copied.#{dlext}")), hello.fetch("extensions").fetch("copied.#{dlext}")
    assert_equal({File.join(File.realpath(copies), "") => File.join(base, "lib")}, Duel::Worker.copies)
  ensure
    ENV.delete(Duel::Config::NATIVE_COPIES)
    Duel::Worker.copies = {}
    $LOADED_FEATURES.reject! { |feature| feature.include?("copied") }
    [copies, File.join(base, "lib")].each { |dir| $LOAD_PATH.delete(dir) }
  end

  # A baseline worker that had the candidate's build loaded before it
  # loaded the baseline (Duel's own json did, in json's repository): what
  # loading the version took off $LOADED_FEATURES still counts.
  def test_main_says_what_it_loaded_twice
    dlext = RbConfig::CONFIG["DLEXT"]
    candidate, base = %w[candidate base].map { |name| project(File.join(tmpdir, name)) }
    [candidate, base].each do |root|
      File.write(File.join(root, "twinned.gemspec"), "")
      File.write(File.join(root, "lib", "twinned.#{dlext}"), "")
      File.write(File.join(root, "lib", "twinned.rb"), %($LOADED_FEATURES << File.join(__dir__, "twinned.#{dlext}")\n))
    end
    early = [File.join(candidate, "lib", "twinned.rb"), File.join(candidate, "lib", "twinned.#{dlext}")]
    $LOADED_FEATURES.push(*early)
    # (A directory above the candidate's, as "." is in many a project.)
    $LOAD_PATH.unshift(tmpdir)
    server, control = Duel::Control.listen(File.join(short_tmpdir, "c.sock"), unix: Duel::Control::UNIX)
    worker = Thread.new { Duel::Worker.main(base, candidate, control) }
    socket = ready(server, worker).accept
    hello = Duel::Message.read(ready(socket, worker))
    socket.close
    worker.join(5)

    assert_equal({"twinned.#{dlext}" => [candidate, base].map { |root| File.realpath(File.join(root, "lib", "twinned.#{dlext}")) }},
      hello.fetch("twice"))
  ensure
    $LOADED_FEATURES.reject! { |feature| feature.include?("twinned") }
    $LOAD_PATH.delete(File.join(base, "lib"))
    $LOAD_PATH.delete(tmpdir)
  end

  def test_main_reads_a_config_file
    root = project(File.join(tmpdir, "configured"), benchmarks: nil)
    FileUtils.mkdir_p(File.join(root, "perf"))
    File.write(File.join(root, "perf", "b.rb"), 'duel("configured") { 1 }')
    File.write(File.join(root, ".duel.rb"), <<~RUBY)
      class ProbeMetric < Duel::Metric; end

      Duel.configure do |c|
        c.benchmarks = "perf/*.rb"
        c.library = ->(r) { ConfigProbe.loaded = r }
        c.metric ProbeMetric
        c.in_worker do |w|
          ConfigProbe.worker = Duel.benchmarks.keys
          w.at_stop { (ConfigProbe.ended << :stopped) && (ConfigProbe.stopped = true) }
        end
        c.measure("probe_metric", per_iteration: 4)
        c.metric("probe_totals") { 1 }.open { ConfigProbe.ended << :opened }.close { ConfigProbe.ended << :closed }
        c.setup { ConfigProbe.ended << :setup }
        c.before_sample { ConfigProbe.ended << :before }
        c.after_iterations { ConfigProbe.ended << :after }
      end
    RUBY
    ConfigProbe.ended = []
    server, control = Duel::Control.listen(File.join(short_tmpdir, "c.sock"), unix: Duel::Control::UNIX)
    worker = Thread.new { Duel::Worker.main(root, root, control, File.join(root, ".duel.rb")) }
    socket = ready(server, worker).accept

    hello = Duel::Message.read(ready(socket, worker))

    assert_equal ["configured"], hello.fetch("benchmarks").map { |b| b.fetch("name") }
    assert_equal ["probe_metric", 4], hello.fetch("metrics").first.values_at("name", "per_iteration"), "the config's metrics, and its changes"
    assert_equal root, ConfigProbe.loaded
    assert_equal ["configured"], ConfigProbe.worker, "its in_worker blocks, once the benchmarks have loaded"
    refute ConfigProbe.stopped
    Duel::Message.write(socket, {"op" => "setup", "name" => "configured"})

    assert_equal({"ok" => true}, Duel::Message.read(socket))
    socket.close
    worker.join(5)

    assert ConfigProbe.stopped, "and their stops, once it's done"
    assert_equal %i[opened setup before after closed stopped], ConfigProbe.ended,
      "its metrics opened, the config's hooks, in the trial, and its metrics closed first"
  ensure
    ConfigProbe.ended = nil
    ConfigProbe.loaded = nil
    ConfigProbe.worker = nil
    ConfigProbe.stopped = nil
  end

  private

  # +io+ (the control socket's listener, or the connection), once the
  # worker running Worker.main on its +thread+ (in this process) has
  # connected, or said something. A worker process that fails before it
  # does exits, closing its end, but a thread leaves it open: so the
  # thread's exception, raised (Thread#join raises it, once it's ended),
  # or a failure after READY seconds, not an accept or a read that waits
  # for ever.
  READY = 30

  def ready(io, thread)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + READY
    until io.wait_readable(0.1)
      thread.join(0)
      flunk "nothing from the worker within #{READY}s" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    end
    io
  end
end

class WorkerHooksTest < DuelTest
  cover "Duel::Worker*"

  # A worker of a plugin's kind of run loads its files, and no others,
  # and a worker of `duel` the benchmarks' (see Config#files): a helper
  # that clashes, in a file of the plugin's kind alone, fails only the
  # first.
  def test_main_loads_the_files_of_its_kind
    root = project(File.join(tmpdir, "checked"))
    config = File.join(root, ".duel.rb")
    File.write(config, %(Duel.configure { |c| c.mode(:check, files: "duel/**/*_check.rb") }\n))
    File.write(File.join(root, "duel", "clash_check.rb"), "def untimed = :mine\n")
    error = with_env(Duel::MODE => "check") { assert_raises(Duel::Error) { Duel::Worker.main(root, root, File.join(short_tmpdir, "c.sock"), config) } }

    assert_match(/clash_check\.rb:1: a helper can't be named untimed/, error.message)
    assert_empty Duel.benchmarks, "not the benchmarks' file"
    Object.send(:remove_method, :untimed)
    File.write(File.join(root, "duel", "clash_check.rb"), "raise 'loaded'\n")
    File.write(File.join(root, "duel", "sample_duel.rb"), "def untimed = :mine\n")
    error = assert_raises(Duel::Error) { Duel::Worker.main(root, root, File.join(short_tmpdir, "c.sock"), config) }

    assert_match(/sample_duel\.rb:1: a helper can't be named untimed/, error.message)
  ensure
    Object.send(:remove_method, :untimed) if Object.private_method_defined?(:untimed, false)
    $LOAD_PATH.delete(File.join(root, "lib"))
  end

  # A helper named as one of Duel's own methods fails the worker, once
  # the benchmarks have loaded.
  def test_main_checks_the_helpers
    root = project(File.join(tmpdir, "clash"))
    File.write(File.join(root, "duel", "duel_helper.rb"), "def untimed = :mine\n")
    File.write(File.join(root, "duel", "helped_duel.rb"), %(require_relative "duel_helper"\n))
    error = assert_raises(Duel::Error) { Duel::Worker.main(root, root, File.join(short_tmpdir, "c.sock")) }

    assert_equal "#{File.join(File.realpath(root), "duel", "duel_helper.rb")}:1: a helper can't be named untimed, Duel's is: rename it", error.message
  ensure
    Object.send(:remove_method, :untimed) if Object.private_method_defined?(:untimed, false)
    $LOAD_PATH.delete(File.join(root, "lib"))
  end

  # A worker whose metrics can't be made still runs its blocks' stops.
  def test_main_with_metrics_it_cant_make
    root = project(File.join(tmpdir, "unmade"))
    File.write(File.join(root, ".duel.rb"), <<~RUBY)
      Duel.configure do |c|
        c.in_worker { |w| w.at_stop { ConfigProbe.stopped = true } }
        c.measure("nope", limit: 2)
      end
    RUBY
    error = assert_raises(Duel::Error) { Duel::Worker.main(root, root, File.join(short_tmpdir, "c.sock"), File.join(root, ".duel.rb")) }

    assert_equal "no metric measures nope (c.measure)", error.message
    assert ConfigProbe.stopped
  ensure
    ConfigProbe.stopped = nil
    $LOAD_PATH.delete(File.join(root, "lib"))
  end

  # Logs when it's closed.
  class Closed < Duel::Metric
    def initialize(log)
      super()
      @log = log
    end

    def close = @log << self.class
  end

  class Other < Closed; end

  # Closing a worker closes its metrics, last first.
  def test_close
    log = []
    worker = Duel::Worker.new
    worker.instance_variable_set(:@metrics, [Closed.new(log), Other.new(log)])
    worker.close

    assert_equal [Other, Closed], log
  end

  # A metric that measures 3 every stretch.
  class Three < Duel::Metric
    def self.measures = {"three" => {kind: :timed}}

    def stop_sample = 3
  end

  # The config's hooks, around every sample. With around_iteration hooks,
  # what pausing and resuming leaves is taken from each iteration (none
  # left of Three's 3 a stretch).
  def test_hooks_and_around
    log = []
    duel("a") { log << :iteration }
    duel("around", around_iteration: ->(iteration) { iteration.call }) { nil }
    hooks = Duel::NO_HOOKS.merge(before_sample: [-> { log << :before }], after_iterations: [-> { log << :after }])
    worker = Duel::Worker.new([Three], hooks: hooks)
    worker.handle("op" => "setup", "name" => "a", "trial" => false)
    worker.handle("op" => "sample", "name" => "a", "n" => 2)

    assert_equal %i[before iteration iteration after], log
    worker.handle("op" => "setup", "name" => "around", "trial" => false)
    reply = worker.handle("op" => "sample", "name" => "around", "n" => 5, "runs" => 2)

    assert_equal 6, reply.fetch("timed").fetch("three"), "two stretches' worth: to the start, and from the stop"
  end

  # A server, on a thread of its own, that counts the commands it's sent
  # (a line each), and answers STATS, itself one, with how many so far.
  class Server
    def initialize
      @client, server = DuelTest.socket_pair
      @thread = Thread.new do
        commands = 0
        while (line = server.gets)
          commands += 1
          server.puts commands if line == "STATS\n"
        end
      end
    end

    def command(text) = @client.puts(text)

    def stats
      @client.puts "STATS"
      Integer(@client.gets)
    end

    def close
      @client.close
      @thread.join
    end
  end

  # Running totals read from a server (Server), costly or not, count only
  # what each iteration sent it: not what its around_iteration hook sent
  # (BEGIN and ROLLBACK) around it, nor the readings' own STATS. Costly to read,
  # they're read only at a sample's ends, not around each iteration.
  def test_a_costly_server_metric_counts_only_the_iterations
    server = Server.new
    reads = 0
    around = lambda do |iteration|
      server.command("BEGIN")
      iteration.call
      server.command("ROLLBACK")
    end
    duel("insert", around_iteration: around) { server.command("INSERT") }
    [false, true].map do |costly|
      config = Duel::Config.new
      metric = config.metric("commands") { (reads += 1) && server.stats }
      metric.costly if costly
      worker = Duel::Worker.new(config.metrics)
      worker.handle("op" => "setup", "name" => "insert")
      worker.handle("op" => "sample", "name" => "insert", "n" => 50, "count" => true) # (learning what the block adds)
      reads = 0
      reply = worker.handle("op" => "sample", "name" => "insert", "n" => 50, "count" => true)

      assert_equal 50, reply.fetch("counted").fetch("commands"), "costly: #{costly}"
      assert_equal costly ? 2 : 104, reads, "around the sample, and the hook, and each iteration"
      worker.close
    end
  ensure
    server&.close
  end
end

class WorkerRequestsTest < DuelTest
  cover "Duel::Worker*"

  def worker
    @worker ||= new_worker
  end

  def new_worker
    duel("hold") { ("x" * (8 << 20)).size }
    duel("spin") { 50_000.times { Math.sqrt(2) } }
    Duel::Worker.new.tap do |w|
      w.handle("op" => "setup", "name" => "hold")
      w.handle("op" => "setup", "name" => "spin")
    end
  end

  # Set up without its trial (for peak memory), a benchmark hasn't run.
  def test_setup_without_a_trial
    runs = 0
    duel("counted") { runs += 1 }
    w = Duel::Worker.new
    w.handle("op" => "setup", "name" => "counted", "trial" => false)

    assert_equal 0, runs
    w.handle("op" => "setup", "name" => "counted")

    assert_equal 1, runs
  end

  # Without a trial, a benchmark's own setup runs in its memory sample.
  def test_memory_without_a_trial
    skip "no way to tell the memory in use here" unless Duel::Native::Memory.used

    duel("set up") do
      once { @input = "x" * 1024 }
      @input.size
    end
    w = Duel::Worker.new
    w.handle("op" => "setup", "name" => "set up", "trial" => false)
    reply = w.handle("op" => "memory", "name" => "set up", "n" => 2)

    assert_kind_of Integer, reply.fetch("peak"), reply.inspect
  end

  def test_memory
    skip "no way to tell the memory in use here" unless Duel::Native::Memory.used

    reply = worker.handle("op" => "memory", "name" => "hold", "n" => 3)

    assert_kind_of Integer, reply.fetch("peak")
    assert_operator reply.fetch("peak"), :>=, 0
    assert worker.hello.fetch("memory")
  end

  # A profile, from a StackProf faked: started once, for every sample
  # (and stopped, however they end), with each sample's stack.
  def test_profile_runs_stackprof_throughout
    results = {frames: {1 => {name: "Duel::Harness#iterate"}, 2 => {name: "a"}}, raw: [2, 1, 2, 3, 1, 1, 1]}
    started = []
    stopped = []
    stack_prof = Module.new do
      define_singleton_method(:start) { |**options| started << options }
      define_singleton_method(:stop) { stopped << GC.enable }
      define_singleton_method(:results) { results }
    end
    runs = 0
    duel("count") { runs += 1 }
    duel("broken") { raise "oops" }
    w = Duel::Worker.new
    w.handle("op" => "setup", "name" => "count", "trial" => false)
    w.handle("op" => "setup", "name" => "broken", "trial" => false)
    required = []
    w.define_singleton_method(:require) { |feature| required << feature }
    reply = with_constants(Object, StackProf: stack_prof) { w.handle("op" => "profile", "name" => "count", "n" => 3, "runs" => 2) }

    assert_equal({"samples" => 4, "frames" => [["Duel::Harness#iterate", 1, 4], ["a", 3, 3]]}, reply)
    assert_equal [{mode: Duel::ProfileSample::MODE, interval: Duel::ProfileSample::INTERVAL, raw: true}], started
    assert_equal [false], stopped, "after every sample (the collector let go)"
    assert_equal 6, runs, "two samples of three"
    assert_equal ["stackprof"], required
    reply = with_constants(Object, StackProf: stack_prof) { w.handle("op" => "profile", "name" => "broken", "n" => 1, "runs" => 1) }

    assert_equal "RuntimeError: oops", reply.fetch("error")
    assert_equal 2, stopped.size, "stopped all the same"
  end

  def test_profile_merges_every_runs_frames
    skip "StackProf is CRuby's, off Windows" unless stackprof?

    reply = worker.handle("op" => "profile", "name" => "spin", "n" => 4, "runs" => 3)
    frames = reply.fetch("frames")

    assert_operator reply.fetch("samples"), :>, 0
    assert(frames.all? { |frame, own, total| frame.is_a?(String) && own <= total })
    assert_equal frames.sort_by { |_, _, total| -total }, frames, "most total first"
    refute_empty frames
  end

  # The timed work and the untimed work of the benchmark below, each a
  # method of its own: a sample taken in either is in its frame, where
  # one could miss a C call as short as Math.sqrt's, and land in the
  # block around it.
  def timed_work = 20_000.times { Math.sqrt(2) }

  def untimed_work = 20_000.times { Math.cbrt(2) }

  # Untimed work, a large share of the run, isn't in its profile.
  def test_a_profile_leaves_untimed_work_out
    skip "StackProf is CRuby's, off Windows" unless stackprof?

    test = self
    duel("partly untimed") do
      untimed { test.untimed_work }
      test.timed_work
    end
    w = Duel::Worker.new
    w.handle("op" => "setup", "name" => "partly untimed")
    names = w.handle("op" => "profile", "name" => "partly untimed", "n" => 1, "runs" => 20).fetch("frames").map(&:first)

    assert_includes names, "WorkerRequestsTest#timed_work"
    refute_includes names, "WorkerRequestsTest#untimed_work"
  end

  # Which of CRuby's JITs is on (an app may turn one on, say): YJIT or
  # ZJIT, or none, where Ruby has neither on, or wasn't built with it,
  # or isn't CRuby (JRuby's and TruffleRuby's have neither).
  def test_jit
    skip "CRuby's alone" unless RUBY_ENGINE == "ruby"

    jit = ->(on) { Object.new.tap { |compiler| compiler.define_singleton_method(:enabled?) { on } } }
    with_constants(RubyVM, YJIT: jit.call(true), ZJIT: jit.call(false)) do
      assert_equal "yjit", Duel::Worker.jit
      assert_nil Duel::Worker.jit(engine: "jruby"), "not CRuby"
    end
    with_constants(RubyVM, YJIT: jit.call(false), ZJIT: jit.call(true)) do
      assert_equal "zjit", Duel::Worker.jit
      assert_nil stub(RubyVM, :const_defined?, ->(name) { name != "ZJIT" }) { Duel::Worker.jit }, "a CRuby built without ZJIT"
    end
    assert_nil with_constants(RubyVM, YJIT: jit.call(false), ZJIT: jit.call(false)) { Duel::Worker.jit }
  end

  # A Ruby with a JIT on, as a version's worker could be (turned on by
  # RUBY_YJIT_ENABLE, say), says so: each JIT this Ruby has.
  def test_jit_of_a_ruby_with_one_on
    skip "CRuby's alone" unless RUBY_ENGINE == "ruby"

    variables = {"yjit" => "RUBY_YJIT_ENABLE", "zjit" => "RUBY_ZJIT_ENABLE"}
    variables.select { |name, _| RubyVM.const_defined?(name.upcase) }.each do |name, variable|
      # (The other unset: Ruby won't run with both, and the tests may.)
      env = variables.values.to_h { |other| [other, (other == variable) ? "1" : nil] }
      said, = Duel::Spawn.open3(:capture2, env, RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-rduel/worker", "-e",
        "print Duel::Worker.jit")

      assert_equal name, said
    end
  end

  # StackProf, where it's installed (it is, here, on CRuby off Windows:
  # see stackprof?).
  def test_profiler
    assert_equal stackprof?, Duel::Worker.profiler?
    assert_equal stackprof?, Duel::Worker.profiler?("ruby")
    Duel::Worker.define_singleton_method(:require) { |_| raise LoadError }

    refute_predicate Duel::Worker, :profiler?
    refute Duel::Worker.profiler?("ruby")
  ensure
    Duel::Worker.singleton_class.remove_method(:require)
  end

  # No profiles on JRuby or TruffleRuby, even with StackProf loadable
  # (TruffleRuby installs it, but it fails to start there): it isn't
  # even required.
  def test_no_profiler_but_on_cruby
    required = []
    Duel::Worker.define_singleton_method(:require) { |feature| required << feature }

    assert Duel::Worker.profiler?("ruby")
    assert_equal ["stackprof"], required
    %w[jruby truffleruby].each { |engine| refute Duel::Worker.profiler?(engine), engine }
    assert_equal ["stackprof"], required, "not required elsewhere"
  ensure
    Duel::Worker.singleton_class.remove_method(:require)
  end
end
