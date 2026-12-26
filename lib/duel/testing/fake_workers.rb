# frozen_string_literal: true

require_relative "../runner"
require_relative "../worker_process"

module Duel
  module Testing
    # Worker processes faked, in this process (see
    # Testing.with_fake_workers), for testing a kind of run (see
    # Config#mode), or a command (see Duel.command), without starting a
    # worker: each answers a sample with measures worked out from its
    # version and the iterations, so every ratio is exact, and every
    # request is logged.
    #
    #   Duel::Testing.with_fake_workers do |workers|
    #     workers.benchmark("parse", meta: {"check" => {"limit" => 1.1}}) do |side, n, _label|
    #       {"timed" => {"cpu" => n * (side == "candidate" ? 110_000 : 100_000)}, "counted" => {}, "heap" => 0}
    #     end
    #     Duel::Testing.compare(dir, dir).passed? # => false: 10% slower
    #   end
    class FakeWorkers
      CPU = {"name" => "cpu", "kind" => "timed", "unit" => "ns", "plural" => "ns", "floor" => 300_000, "unit_ns" => 1, "limit" => nil, "per_iteration" => 0,
             "size_samples" => true, "per_sample" => 0, "cpu_floor" => 0, "across" => true}.freeze
      ALLOCATIONS = {"name" => "allocations", "kind" => "counted", "unit" => nil, "plural" => nil, "floor" => 0, "unit_ns" => 1, "limit" => nil,
                     "per_iteration" => 0.5, "size_samples" => true, "per_sample" => 0, "cpu_floor" => 0, "across" => true}.freeze

      # Every request, as [label, op, name, args], and each worker's
      # arguments when it was made, as [label, root, candidate_root, dir,
      # options].
      attr_reader :log, :made

      # What every worker says it has.
      attr_accessor :metrics, :memory, :profiler, :jit

      # What the DSL methods recorded (as a worker's hello has it: see
      # Duel.record), by key.
      attr_accessor :records

      # Each version's Ruby (RUBY_DESCRIPTION), native extensions
      # ({feature => path}), those loaded twice ({feature => paths}), the
      # candidate's Ruby files that it loaded (paths), directories gems
      # are installed in and files it went on without ({path => why}), by
      # version.
      attr_reader :rubies, :extensions, :twice, :foreign, :gem_dirs, :broken

      # Each version's CPU time per iteration, in nanoseconds (by default).
      attr_reader :per_iteration

      # The resident memory of each worker, in bytes, by its label, where a
      # test says (it can't be told otherwise).
      attr_reader :resident

      # The memory each version's JIT has for its code, in bytes, by
      # version (nil: it doesn't say).
      attr_reader :code

      # What each version's JIT counts (see Worker#ask_jit), before and after
      # an iteration, by version.
      attr_reader :counters

      # How long each lap of a benchmark takes as a new worker warms it up
      # (see Worker#laps), in nanoseconds, by version, window by window:
      # each starts again at the first, and stays at the last.
      attr_reader :laps

      def initialize
        @log = []
        @made = []
        @lock = Mutex.new
        @metrics = [CPU, ALLOCATIONS]
        @memory = true
        @profiler = true
        @benchmarks = {}
        @records = {}
        @only = {}
        @measures = {}
        @failures = {}
        @per_iteration = {"baseline" => 100_000, "candidate" => 100_000}
        @peaks = {"baseline" => [], "candidate" => []}
        @profiles = {}
        @rubies = {"baseline" => RUBY_DESCRIPTION, "candidate" => RUBY_DESCRIPTION}
        @extensions = {"baseline" => {}, "candidate" => {}}
        @twice = {"baseline" => {}, "candidate" => {}}
        @foreign = {"baseline" => [], "candidate" => []}
        @gem_dirs = {"baseline" => [], "candidate" => []}
        @broken = {"baseline" => {}, "candidate" => {}}
        @resident = {}
        @code = {}
        @laps = {}
        @counters = {}
      end

      # A benchmark (as a worker's hello has it), whose measures are the
      # block's, given the version, the iterations and the worker's label,
      # or by default CPU time per_iteration, two allocations and 1 KB per
      # iteration. A +process+ benchmark's runs (see Worker#run) are the
      # block's too (of one iteration), with a "peak" of their own (by
      # default, 1 MB), and the CPU time "taken" by the whole process (by
      # default, what's timed). Its +meta+ is what its kind of run knows of it (see
      # DSL#duel's meta:). With +only+, a version ("baseline" or
      # "candidate"), only that version's workers define it. Its +file+ is the
      # one that defines it.
      def benchmark(name, judge: %w[timed counted], process: nil, meta: {}, only: nil, file: "/fake/fake_duel.rb", &measures)
        @only[name] = only
        @benchmarks[name] = {"name" => name, "judge" => judge, "process" => process, "meta" => meta, "file" => file}
        @measures[name] = measures || lambda do |side, iterations, _label|
          {"timed" => {"cpu" => iterations * per_iteration.fetch(side) { per_iteration.fetch("candidate") }}, "counted" => {"allocations" => iterations * 2},
           "heap" => iterations * 1024}
        end
      end

      # Those that +side+'s workers define, or either's.
      def benchmarks(side = nil) = @benchmarks.reject { |name, _| side && ![nil, side].include?(@only.fetch(name)) }

      # Makes +label+'s +op+ of +name+ (nil: any) raise +error+.
      def fail(label, op, name = nil, error: Failed.new("#{label}: RuntimeError: oops")) = @failures[[label, op, name]] = error

      # Each fresh worker's peak memory, in turn, by version.
      def peaks(side, *bytes) = @peaks.fetch(side).concat(bytes)

      def profile(side, profile) = @profiles[side] = profile

      # Logs a request, as [label, op, name, args] (a stop, as [label,
      # "stop"]).
      # @api private
      # mutant:disable -- the lock is for workers' threads, which a test can't race
      def record(entry) = @lock.synchronize { @log << entry }

      # The requests logged of +op+, as [label, name, args].
      # mutant:disable -- the lock is for workers' threads, which a test can't race
      def requests(op) = @lock.synchronize { @log.select { |entry| entry[1] == op }.map { |label, _, name, args| [label, name, args] } }

      # A worker, faked (see Testing.with_fake_workers), made as
      # WorkerProcess.new is: or what #fail said its "new" raises.
      # @api private
      def make(label, root, candidate_root, dir, **options)
        error = @failures[[label, "new", nil]]
        raise error if error

        keep([label, root, candidate_root, dir, options])
        Worker.new(self, label)
      end

      # What a +worker+ answers to its request +op+ of the benchmark
      # +name+d, with +args+: or what #fail said it raises.
      # @api private
      def answer(worker, op, name, args)
        error = @failures[[worker.label, op, name]] || @failures[[worker.label, op, nil]]
        raise error if error

        @benchmarks.fetch(name)
        case op
        when "sample"
          measured = @measures.fetch(name).call(worker.side, args.fetch(:n), worker.label)
          none = {} #: Hash[String, untyped]
          {"timed" => measured.fetch("timed"), "least" => measured["least"], "longest" => measured["longest"], "total" => measured["total"],
           "counted" => args.fetch(:count) ? measured.fetch("counted") : none,
           "heap" => measured.fetch("heap"), "details" => measured.fetch("details", none), "meta" => measured["meta"]}.compact
        when "run"
          measured = @measures.fetch(name).call(worker.side, 1, worker.label)
          none = {} #: Hash[String, untyped]
          timed = measured.fetch("timed")
          {"timed" => timed, "taken" => measured.fetch("taken", timed.fetch("cpu")), "counted" => none, "heap" => 0, "peak" => measured.fetch("peak", 1 << 20)}
        when "memory" then {"peak" => next_peak(worker.side)}
        when "laps" then {"laps" => next_laps(worker)}
        when "jit"
          none = {} #: Hash[String, untyped]
          before, after = @counters.fetch(worker.side) { [none, none] }
          {"before" => before, "after" => after, "iterations" => 1}
        when "stretch" then {"code" => @code[worker.side]}
        when "profile" then @profiles.fetch(worker.side)
        else {"ok" => true}
        end
      end

      private

      # Keeps a worker's arguments as it's made (see #made).
      # mutant:disable -- the lock is for workers' threads, which a test can't race
      def keep(made) = @lock.synchronize { @made << made }

      # The next fresh worker's peak memory, of +side+'s (see #peaks).
      # mutant:disable -- the lock is for workers' threads, which a test can't race
      def next_peak(side) = @lock.synchronize { @peaks.fetch(side).shift }

      # The next window of +worker+'s laps (see #laps), or where a test
      # says none, one lap of an iteration.
      def next_laps(worker)
        windows = @laps.fetch(worker.side) { [[per_iteration.fetch(worker.side) { per_iteration.fetch("candidate") }]] }
        windows.fetch(worker.window) { windows.last }
      end

      public

      # A worker process, faked.
      class Worker
        attr_reader :label

        def initialize(workers, label)
          @workers = workers
          @label = label
        end

        # Its version, or of a run on more than two runtimes, "runtime 3",
        # and on (see Side.name_of).
        def side
          named = label.partition("-").first
          Side::LABELS.invert.fetch(named) { "runtime #{named.delete_prefix("rt").delete_prefix("0")}" }
        end

        # How many windows of laps it has been asked for before.
        def window = @window = (@window || -1) + 1

        def benchmarks = @workers.benchmarks(side)

        def records = @workers.records

        def metrics = @workers.metrics

        def memory = @workers.memory

        def profiler = @workers.profiler

        # (A JIT on in every worker, by its name, or in one version's, by
        # {version => its name}.)
        def jit
          case (jit = @workers.jit)
          when Hash then jit[side]
          else jit
          end
        end

        def request(op, name, **args)
          raise IOError, "closed stream" if @stopped

          @workers.record([label, op, name, args])
          @workers.answer(self, op, name, args)
        end

        def resident = @workers.resident[label]

        def kill = @workers.record([label, "kill"])

        def sample(name, n, runs: 1, count: false) = request("sample", name, n: n, runs: runs, count: count)

        def description = its(@workers.rubies)

        def extensions = its(@workers.extensions)

        def twice = its(@workers.twice)

        def foreign = its(@workers.foreign)

        def gem_dirs = its(@workers.gem_dirs)

        def broken = its(@workers.broken)

        # A run of a process benchmark (logged as a "run" of the benchmark
        # whose process it is).
        def run(process)
          found = benchmarks.find { |_, benchmark| benchmark.fetch("process") == process }
          raise ArgumentError, "no benchmark runs #{process}" unless found

          request("run", found.first, process: process)
        end

        # What +each+ has for its version: a third runtime's is the
        # candidate's, unless a test says.
        def its(each) = each.fetch(side) { each.fetch("candidate") }

        def stop
          @stopped = true
          @workers.record([label, "stop"])
        end
      end
    end
  end
end
