# frozen_string_literal: true

# Worker processes faked, in this process (see DuelTest#with_fake_workers):
# each answers a sample with measures worked out from its version and the
# iterations, so every ratio is exact, and every request is logged.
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
  # ({feature => path}), those loaded twice ({feature => paths}) and
  # directories gems are installed in, by version.
  attr_reader :rubies, :extensions, :twice, :gem_dirs

  # Each version's CPU time per iteration, in nanoseconds (by default).
  attr_reader :per_iteration

  def initialize
    @log = []
    @made = []
    @lock = Mutex.new
    @metrics = [CPU, ALLOCATIONS]
    @memory = true
    @profiler = true
    @jit = nil
    @benchmarks = {}
    @records = {}
    @measures = {}
    @failures = {}
    @per_iteration = {"baseline" => 100_000, "candidate" => 100_000}
    @peaks = {"baseline" => [], "candidate" => []}
    @profiles = {}
    @rubies = {"baseline" => RUBY_DESCRIPTION, "candidate" => RUBY_DESCRIPTION}
    @extensions = {"baseline" => {}, "candidate" => {}}
    @twice = {"baseline" => {}, "candidate" => {}}
    @gem_dirs = {"baseline" => [], "candidate" => []}
  end

  # A benchmark (as a worker's hello has it), whose measures are the
  # block's, given the version, the iterations and the worker's label,
  # or by default CPU time per_iteration, two allocations and 1 KB per
  # iteration. A +process+ benchmark's runs (see Worker#run) are the
  # block's too (of one iteration), with a "peak" of their own (by
  # default, 1 MB). Its +meta+ is what its kind of run knows of it (see
  # DSL#duel's meta:).
  def benchmark(name, judge: %w[timed counted], process: nil, meta: {}, &measures)
    @benchmarks[name] = {"name" => name, "judge" => judge, "process" => process, "meta" => meta}
    @measures[name] = measures || lambda do |side, iterations, _label|
      {"timed" => {"cpu" => iterations * per_iteration.fetch(side)}, "counted" => {"allocations" => iterations * 2},
       "heap" => iterations * 1024}
    end
  end

  def benchmarks = @benchmarks.dup

  # Makes +label+'s +op+ of +name+ (nil: any) raise +error+.
  def fail(label, op, name = nil, error: Duel::Failed.new("#{label}: RuntimeError: oops")) = @failures[[label, op, name]] = error

  # Each fresh worker's peak memory, in turn, by version.
  def peaks(side, *bytes) = @peaks.fetch(side).concat(bytes)

  def profile(side, profile) = @profiles[side] = profile

  def record(entry) = @lock.synchronize { @log << entry }

  # The requests logged of +op+, as [label, name, args].
  def requests(op) = @lock.synchronize { @log.select { |entry| entry[1] == op }.map { |label, _, name, args| [label, name, args] } }

  def make(label, root, candidate_root, dir, **options)
    error = @failures[[label, "new", nil]]
    raise error if error

    @lock.synchronize { @made << [label, root, candidate_root, dir, options] }
    Worker.new(self, label)
  end

  def answer(worker, op, name, args)
    error = @failures[[worker.label, op, name]] || @failures[[worker.label, op, nil]]
    raise error if error

    @benchmarks.fetch(name)
    case op
    when "sample"
      measured = @measures.fetch(name).call(worker.side, args.fetch(:n), worker.label)
      {"timed" => measured.fetch("timed"), "least" => measured["least"], "longest" => measured["longest"], "counted" => args.fetch(:count) ? measured.fetch("counted") : {},
       "heap" => measured.fetch("heap"), "details" => measured.fetch("details", {})}.compact
    when "run"
      measured = @measures.fetch(name).call(worker.side, 1, worker.label)
      {"timed" => measured.fetch("timed"), "counted" => {}, "heap" => 0, "peak" => measured.fetch("peak", 1 << 20)}
    when "memory" then {"peak" => @lock.synchronize { @peaks.fetch(worker.side).shift }}
    when "profile" then @profiles.fetch(worker.side)
    else {"ok" => true}
    end
  end

  # A worker process, faked.
  class Worker
    attr_reader :label

    def initialize(workers, label)
      @workers = workers
      @label = label
    end

    def side = Duel::Side::LABELS.key(label.split("-").first)

    def benchmarks = @workers.benchmarks

    def records = @workers.records

    def metrics = @workers.metrics

    def memory = @workers.memory

    def profiler = @workers.profiler

    # (A JIT on in every worker, by its name, or in one version's, by
    # {version => its name}.)
    def jit = @workers.jit.is_a?(Hash) ? @workers.jit[side] : @workers.jit

    def request(op, name, **args)
      raise IOError, "closed stream" if @stopped

      @workers.record([label, op, name, args])
      @workers.answer(self, op, name, args)
    end

    def sample(name, n, runs: 1, count: false) = request("sample", name, n: n, runs: runs, count: count)

    def description = @workers.rubies.fetch(side)

    def extensions = @workers.extensions.fetch(side)

    def twice = @workers.twice.fetch(side)

    def gem_dirs = @workers.gem_dirs.fetch(side)

    # A run of a process benchmark (logged as a "run" of the benchmark
    # whose process it is).
    def run(process)
      name = @workers.benchmarks.find { |_, benchmark| benchmark.fetch("process") == process }.first
      request("run", name, process: process)
    end

    def stop
      @stopped = true
      @workers.record([label, "stop"])
    end
  end
end

class DuelTest
  # Yields FakeWorkers that every WorkerProcess.new makes during the
  # block.
  def with_fake_workers
    workers = FakeWorkers.new
    stub(Duel::WorkerProcess, :new, ->(*args, **options) { workers.make(*args, **options) }) { yield workers }
  end
end
