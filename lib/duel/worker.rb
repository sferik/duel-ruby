# frozen_string_literal: true

require "rbconfig"
require "rubygems" # (ZRuby starts without it)
require "socket"
require_relative "../duel"
require_relative "context"
require_relative "message"
require_relative "control"
require_relative "profile"

module Duel
  # A worker process: loads one version of the code and the candidate's
  # benchmarks, and answers the runner's requests. Started (see
  # WorkerProcess) with Worker.main(VERSION_ROOT, CANDIDATE_ROOT, CONTROL
  # [, CONFIG]), it gives its main object the DSL, loads the benchmarks,
  # connects to the runner at CONTROL (see Control), sends what it has
  # (see #hello), and answers each request with a reply (see Message).
  # (Not over stdin: a JRuby started by JRuby sees its stdin pipe
  # closed.)
  # @api private
  class Worker
    # The built-in metrics, outermost first: allocations (CRuby's objects,
    # or JRuby's bytes) inside instructions, whose counter allocates as
    # it's read (a sample's own allocations are none but the benchmark's),
    # and CPU time innermost. But on JRuby on Windows, JRuby's bytes are
    # innermost, inside CPU time, whose readings of Windows's cycles
    # (through Fiddle: see CycleClock) allocate there.
    # simplecov:disable JRuby on Windows's (its test run covers it).
    BUILT_IN = if Platform::JRUBY_ON_WINDOWS
      [Metrics::Instructions, Metrics::Allocations, Metrics::CPU, Metrics::AllocatedBytes].freeze
    else
      [Metrics::Instructions, Metrics::Allocations, Metrics::AllocatedBytes, Metrics::CPU].freeze
    end
    # simplecov:enable

    def self.main(version_root, candidate_root, control, config_path = nil)
      config = config_path ? Duel.load_config(config_path) : (Duel.config = Config.new(candidate_root))
      # (What was loaded before the version, which loading it may take off
      # $LOADED_FEATURES, to load its own over: see Worker.twice.)
      before = $LOADED_FEATURES.dup
      root = File.expand_path(version_root)
      copies = ENV[Config::NATIVE_COPIES]
      self.copies = {File.join(File.realpath(copies), "") => File.join(root, "lib")} if copies
      config.load_into(root, copies: copies)
      TOPLEVEL_BINDING.receiver.extend(DSL)
      # (A worker loads its kind of run's files alone: see Config#files.)
      broken = load_files(config.files_of(Duel.mode), config.root)
      Context.check
      stops = Stops.new
      config.in_workers.each { |block| block.call(stops) }
      begin
        # The benchmarks are the only work in this process: it starts tidy.
        GC.start
        # (Only a baseline's: the candidate's own code is the candidate's.)
        candidate = File.expand_path(candidate_root)
        worker = new(config.metrics, config.measures, hooks: config.hooks, before: before, broken: broken,
          candidate_lib: (File.join(candidate, "lib") unless candidate == root))
        begin
          socket = Control.connect(control)
          Message.write(socket, worker.hello)
          while (request = Message.read(socket))
            Message.write(socket, worker.handle(request))
          end
        ensure
          worker.close
        end
      ensure
        stops.run
      end
    end

    # Loads +files+ (of benchmarks). One that raises (or exits, or recurses
    # until it's out of stack) fails the worker, but
    # where it's to go on without it (PARTIAL): returned are those, by their
    # path in +root+, with why. (The benchmarks that such a file defined
    # before it raised are left out, as they may lack what comes after
    # them: its setup, say.)
    def self.load_files(files, root, partial: ENV.key?(PARTIAL))
      broken = {} #: Hash[String, String]
      files.each do |file|
        defined = Duel.benchmarks.keys
        begin
          load file
        rescue Exception => e # rubocop:disable Lint/RescueException
          # (Any but a signal: JRuby's, out of stack, is a Java error.)
          raise if !partial || e.is_a?(SignalException)

          Duel.benchmarks.keep_if { |name, _| defined.include?(name) }
          broken[file.delete_prefix(File.join(root, ""))] = Message.why(e).partition("\n").first
        end
      end
      broken
    end

    # Its metric instances: the plugins' outermost, then the built-in
    # ones, CPU innermost (see Worker.made). +hooks+: the configuration's
    # (see Harness). +before+: the features loaded before the version was
    # (see Worker.main). +candidate_lib+: the candidate's lib/, for a
    # baseline's (see Worker.foreign). +broken+: the files that it couldn't
    # load (see Worker.load_files).
    def initialize(plugin_metrics = [], measures = {}, hooks: NO_HOOKS, before: [], candidate_lib: nil, broken: {})
      @broken = broken
      @before = before
      @candidate_lib = candidate_lib
      @metrics, @specs = Worker.made(plugin_metrics + BUILT_IN, measures)
      @benchmarks = Duel.benchmarks
      @hooks = hooks
      @harnesses = {}
    end

    # Closes its metrics (see Metric#close), last first, as it ends.
    def close = @metrics.reverse_each(&:close)

    # +metrics+ (classes) made and opened (Metric#open), and their
    # measures' specs: only those available here, with +measures+
    # (Config#measure) changing their settings (each metric's own too:
    # Metric#settings), and leaving out those skipped (and a metric whose
    # measures all are). Two that measure the same name, a change to one
    # none measures, or a setting there isn't, fail.
    def self.made(metrics, measures)
      metrics.each { |metric| metric.measures.each { |name, settings| Metric.check(name, settings) } }
      names = metrics.flat_map { |metric| metric.measures.keys }
      twice = names.tally.select { |_, count| count > 1 }.keys
      raise Error, "more than one metric measures #{twice.join(", ")}" unless twice.empty?
      unknown = measures.keys - names
      raise Error, "no metric measures #{unknown.join(", ")} (c.measure)" unless unknown.empty?

      skipped = measures.select { |_, settings| settings[:skip] }.keys
      made = metrics.select(&:available?).reject { |metric| (metric.measures.keys - skipped).empty? }.map(&:new)
      made.each do |metric|
        metric.settings = metric.class.settings(measures)
        metric.open
      end
      [made, made.flat_map { |metric| metric.class.specs(measures) }.reject { |spec| skipped.include?(spec.fetch("name")) }]
    end

    # What the runner learns first: the benchmarks (and what the DSL
    # methods recorded besides: see Duel.record), the metrics, whether peak
    # memory and profiles can be measured here, which of CRuby's JITs is
    # on, and the files that it went on without.
    def hello
      {"benchmarks" => @benchmarks.values.map(&:to_h), "records" => Duel.records, "metrics" => @specs, "ruby" => RUBY_DESCRIPTION,
       "memory" => !Native::Memory.used.nil?, "profiler" => Worker.profiler?, "jit" => Worker.jit,
       "extensions" => Worker.extensions, "twice" => Worker.twice(@before + $LOADED_FEATURES), "foreign" => Worker.foreign($LOADED_FEATURES - @before, @candidate_lib),
       "gem_dirs" => Worker.gem_dirs, "broken" => @broken}
    end

    # The native extensions loaded (CRuby's and TruffleRuby's builds, and
    # JRuby's jars), as {feature => real path}: a feature is the path
    # from the directory on the load path it was found in (the deepest,
    # of several), "my_gem/my_gem.bundle", say, or else its file's name.
    # (For the runner to check each version loaded its own builds: see
    # Lane#check_builds.) Of a feature loaded from more than one file, the
    # last.
    def self.extensions(features = $LOADED_FEATURES, load_path = $LOAD_PATH, from = copies) =
      loaded(features, load_path, from).transform_values(&:last)

    # The native extensions of +features+ loaded from more than one file,
    # as {feature => real paths}, in the order they loaded. In a baseline
    # worker, one of the candidate's that something required before the
    # worker loaded the version (Duel's own json, in json's repository,
    # say), and then the version's own: as an extension can't be
    # unloaded, both stay loaded. (For the runner to fail: see
    # Lane#check_builds.)
    def self.twice(features, load_path = named_from, from = copies) =
      loaded(features, load_path, from).select { |_, paths| paths.size > 1 }

    # The Ruby files of +features+ that are in +lib+, the candidate's lib/,
    # of a baseline worker (none for the candidate's): code of the
    # candidate's that it loaded once its version had, which ran in place
    # of the baseline's own. (For the runner to fail: see
    # Lane#check_builds.)
    def self.foreign(features, lib)
      return [] unless lib

      # (A feature is by its real path where it was required relative to a
      # file, and by the load path's where it wasn't.)
      dirs = [lib, (File.realpath(lib) if File.exist?(lib))].compact.map { |dir| File.join(dir, "") }
      features.select { |feature| feature.end_with?(".rb") && dirs.any? { |dir| feature.start_with?(dir) } }
    end

    # The directories that name what was loaded twice (see .twice): the
    # load path, and the candidate's lib/ as well. In a baseline worker it
    # may not be on the load path, as the version's own is: its extension,
    # required by its path, would be named from a directory above it that
    # is ("." or the project's, say), and not as the version's is.
    def self.named_from(load_path = $LOAD_PATH, root = Duel.config.root) = load_path + [File.join(root, "lib")]

    # The native extensions loaded, as {feature => real paths}, each of
    # this worker's copies (+copies+: see .copies) as the file it's a copy
    # of. A directory on the load path names what's in it by its real
    # path too: an extension required by its path (require_relative) is
    # loaded by its real path, whatever links the load path is through.
    def self.loaded(features, load_path, copies)
      expanded = load_path.map { |dir| File.expand_path(dir) }
      dirs = expanded.map { |dir| File.join(dir, "") } + gem_dirs(expanded)
      features.select { |feature| File.absolute_path?(feature) && feature.end_with?(".#{RbConfig::CONFIG.fetch("DLEXT")}") }.group_by do |path|
        dir = dirs.select { |prefix| path.start_with?(prefix) }.max_by(&:size)
        dir ? path.delete_prefix(dir) : File.basename(path)
      end.transform_values { |paths| paths.map { |path| original(File.realpath(path), copies) }.uniq }
    end

    # The file +path+ (a real path) is a copy of, where it's in a directory
    # of +copies+ ({copies' directory => the lib/ they're of}), as a real
    # path, or else +path+.
    def self.original(path, copies)
      found = copies.find { |copied, _| path.start_with?(copied) } or return path
      dir, lib = found
      File.realpath(File.join(lib, path.delete_prefix(dir)))
    end

    # This worker's copies of its version's native extensions (see
    # Lane.copy_native), as {their directory (a real path, ending in "/")
    # => the lib/ they're of}, or none.
    @copies = {}
    class << self
      attr_accessor :copies
    end

    # The directories gems are installed in, Gem.path's that are there, as
    # real paths ending in "/". Under Bundler, Gem.path is its bundle's
    # (vendor/bundle/ruby/4.0.0, say, with its git gems in bundler/gems).
    # (For the runner to tell an installed gem's extension from a build,
    # where the bundle is in a version's tree: see Lane#check_builds.)
    def self.gem_dirs(dirs = Gem.path)
      dirs.select { |dir| File.directory?(dir) }.map { |dir| File.join(File.realpath(dir), "") }.uniq
    end

    # CRuby's JITs, as RubyVM names them: YJIT, and since Ruby 4.0, ZJIT.
    # Ruby runs one at most.
    JITS = %w[YJIT ZJIT].freeze

    # Which of CRuby's JITs is on ("yjit" or "zjit"), which the version may
    # have turned on as it loaded, for a longer warm-up (CRUBY_JIT_WARM),
    # or nil: none, or a Ruby (+engine+) other than CRuby, which has
    # neither. (A CRuby built without one has no RubyVM constant for it.)
    def self.jit(engine: RUBY_ENGINE)
      return unless engine == "ruby"

      JITS.find { |name| RubyVM.const_defined?(name) && RubyVM.const_get(name).enabled? }&.downcase
    end

    # Whether StackProf is installed, for profiles: on CRuby (+engine+)
    # only. TruffleRuby installs it, but it fails to start there, and
    # JRuby can't install it.
    def self.profiler?(engine = RUBY_ENGINE)
      return false unless engine == "ruby"

      require "stackprof"
      true
    rescue LoadError
      false
    end

    # Answers a request: setup, sample or teardown of a benchmark. Errors
    # are answered, not raised.
    def handle(request)
      name = request.fetch("name")
      case request.fetch("op")
      when "setup" then setup(name, request.fetch("trial", true))
      when "sample" then sample(name, request.fetch("n"), request.fetch("count", false), request.fetch("runs", 1))
      when "memory" then memory(name, request.fetch("n"))
      when "profile" then profile(name, request.fetch("n"), request.fetch("runs"))
      when "teardown" then teardown(name)
      else raise ArgumentError, "unknown request #{request}"
      end
    rescue Exception => e # rubocop:disable Lint/RescueException
      {"error" => Message.why(e), "backtrace" => e.backtrace.first(5)}
    end

    # The geometric mean of +values+, a metric's of each case. A value
    # that isn't positive (a case too quick for the metric to see) counts
    # as the least positive one, in the metric's own units, so it weighs
    # little whatever they are, and where none is positive the mean is 0.
    # Integers give an Integer.
    def self.geometric_mean(values)
      least = values.select(&:positive?).min or return values.all?(Integer) ? 0 : 0.0
      mean = Math.exp(values.sum { |value| Math.log(value.positive? ? value : least) } / values.size)
      values.all?(Integer) ? mean.round : mean
    end

    # One sample of a benchmark with cases (see DSL#duel's cases:), of
    # +each+ case's: each timed metric's geometric mean (see
    # .geometric_mean: rounded where every case's is an Integer,
    # as CPU time's nanoseconds are), so each case counts as much as
    # another, however long it takes, the counts of them all, and the heap
    # of the case that allocates the most: each case runs on its own, so
    # it's that case's heap that HEAP_CAP caps (see Lane#calibrate). Each
    # timed metric's "least" and "longest" are its quickest case's and its
    # slowest's: samples are sized, and judged above their floors, by the
    # quickest (see Lane#calibrate), so every case's own time is long
    # enough to measure, and an iteration is long by the slowest (as
    # duel-rank's report says a pair's is). Its "total" is every case's
    # together, the time the sample took, which caps its size (see
    # Lane#most_for_cases). What a metric says of it (Metric#details) is
    # what it said of each case, by the case's name (of +names+), as its
    # counts are each case's. (Each sample's meta is merged: where cases
    # keep the same key, the last one stays.)
    def self.mean_of(each, names)
      first = each.first
      cases = first.fetch("timed").to_h { |metric, _| [metric, each.map { |sample| sample.fetch("timed").fetch(metric) }] }
      timed = cases.transform_values { |values| geometric_mean(values) }
      least = cases.transform_values(&:min)
      longest = cases.transform_values(&:max)
      total = cases.transform_values(&:sum)
      counted = first.fetch("counted").to_h { |metric, _| [metric, each.sum { |sample| sample.fetch("counted").fetch(metric) }] }
      mean = {"timed" => timed, "least" => least, "longest" => longest, "total" => total, "counted" => counted, "heap" => each.map { |sample| sample.fetch("heap") }.max,
              "details" => case_details(each, names)} #: sampled
      kept = each.filter_map { |sample| sample["meta"] }
      mean["meta"] = kept.reduce(:merge) unless kept.empty?
      mean
    end

    # What metrics said of +each+ case's sample, by measure: each case's
    # text, after its name (of +names+), where it said any.
    def self.case_details(each, names)
      # (Every case's sample has its details: see #sampled.)
      said = each.map { |sample| sample.fetch("details") } #: Array[Hash[String, String]]
      said.flat_map(&:keys).to_h do |measure|
        [measure, said.each_with_index.filter_map { |details, i| "#{names.fetch(i)}: #{details.fetch(measure)}" if details.key?(measure) }.join(" / ")]
      end
    end

    private

    # Runs its setup hooks, then (if +trial+) the benchmark once,
    # unmeasured (see Harness#trial).
    def setup(name, trial)
      harness = Harness.new(@benchmarks.fetch(name), @hooks)
      harness.prepare
      harness.trial if trial
      @harnesses[name] = harness
      {"ok" => true}
    end

    # Runs +n+ iterations +runs+ times, less what pausing and resuming
    # around each iteration leaves (see Harness#leak), and reports each
    # timed metric's least (interference only ever adds time, so the
    # least is the closest to what the code itself costs) and the last
    # run's counts.
    def sample(name, n, count, runs)
      harness = @harnesses.fetch(name)
      definition = harness.definition
      cases = definition.inputs
      return sampled(harness, n, count, runs) unless cases

      each = cases.map do |input|
        harness.input = input
        sampled(harness, n, count, runs)
      end
      # (With cases, so with their names.)
      names = definition.case_names #: Array[String]
      Worker.mean_of(each, names)
    end

    # A sample of +harness+'s benchmark (see #sample), of its case's, for
    # a benchmark with cases.
    def sampled(harness, n, count, runs)
      leak = harness.leak(@metrics)
      samples = Array.new(runs) do
        harness.sample(@metrics, n: n, counting: count).tap do |sample|
          harness.run(n, sample)
          sample.less(leak)
        end
      end
      timed = samples.first.timed.to_h { |metric| [metric, samples.map { |s| s.timed.fetch(metric) }.min] }
      sampled = {"timed" => timed, "counted" => samples.last.counted, "heap" => samples.last.heap, "details" => samples.last.details} #: sampled
      # (Only what samples kept, where any did: see Sample#meta.)
      kept = samples.select(&:meta?).map(&:meta)
      sampled["meta"] = kept.reduce(:merge) unless kept.empty?
      sampled
    end

    # The peak memory of +n+ iterations (see MemorySample), in bytes.
    def memory(name, n)
      sample = MemorySample.new
      @harnesses.fetch(name).run_memory(n, sample)
      {"peak" => sample.peak}
    end

    # A profile of +runs+ samples of +n+ iterations (see ProfileSample
    # and Profile.of). StackProf runs throughout: started again for each
    # stretch, its timer would start again too, and never sample a
    # stretch shorter than its interval.
    def profile(name, n, runs)
      require "stackprof"
      harness = @harnesses.fetch(name)
      StackProf.start(mode: ProfileSample::MODE, interval: ProfileSample::INTERVAL, raw: true)
      begin
        runs.times { harness.run(n, ProfileSample.new) }
      ensure
        StackProf.stop
      end
      Profile.of(StackProf.results)
    end

    def teardown(name)
      @harnesses.delete(name)&.finish
      {"ok" => true}
    end
  end
end
