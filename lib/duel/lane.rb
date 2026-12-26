# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "../duel"
require_relative "judging"
require_relative "measuring"
require_relative "memory_watch"
require_relative "platform"
require_relative "process_sample"
require_relative "resource"
require_relative "result"
require_relative "stats"
require_relative "worker_process"

module Duel
  # Workers of both versions, taking turns: Settings#processes of each
  # (PROCESSES, by default). Where things landed in one process's memory
  # can make the very same code a few percent faster or slower for that
  # process's whole life, so the interval is over the workers, where
  # they're enough for one (see #judge_processes), and not over the
  # pairs, which share them. Each worker has its own resources
  # (Config#prepare(:worker)).
  # @api private
  class Lane
    # CPU time (or a plugin's timed metric's equivalent) a run aims for:
    # long enough that a clock's resolution is lost in it. A sample is the
    # fastest of RUNS runs.
    TARGET_NS = 1_000_000
    RUNS = 5
    WARMUP = 5
    # A process benchmark's pairs before any are measured (of one run
    # each), and the most runs a sample of it takes (unless it says: see
    # DSL#duel_process): as many as take PROCESS_SAMPLE_NS of CPU time,
    # each sample the fastest of them.
    PROCESS_WARMUP = 1
    PROCESS_RUNS = 3
    PROCESS_SAMPLE_NS = 1_000_000_000
    # The most a run may allocate, in bytes (see Sample#heap): it all stays
    # until the run is over, as the garbage collector is held off.
    HEAP_CAP = 64 << 20
    # The most CPU time (or a plugin's timed metric's equivalent) a run of
    # a sample of cases (see DSL#duel's cases:) takes, every case's, where its
    # quickest case would have it take more (see Lane#most_for_cases).
    CASES_SAMPLE_NS = 1e9
    # Pairs are taken in rounds of STEP until the verdict is clear (a
    # process benchmark's: see #judge).
    STEP = 10
    MAX_PAIRS = 60
    # A benchmark judged by process (see #judge_processes) is decided from
    # its MIN_ROUNDS-th round of a sample from every worker, a sample
    # each takes, and up to PROCESS_PAIRS pairs.
    MIN_ROUNDS = 4
    PROCESS_PAIRS = 120
    # Counts are each version's fewest in COUNTS samples, or where a
    # version is on JRuby, JRUBY_COUNTS: its count of bytes allocated
    # takes one of two values, some 31 bytes an iteration apart, sample by
    # sample, and the fewest of more are the lower one.
    COUNTS = 3
    JRUBY_COUNTS = 10
    # A count by process (see #count_by_process) is each worker's fewest
    # in COUNT_ROUNDS rounds of a sample from every worker.
    COUNT_ROUNDS = 3
    # Peak memory is each version's least in MEMORY_SAMPLES fresh workers.
    MEMORY_SAMPLES = 3
    # A profile: PROFILE_SAMPLES samples of the benchmark (some 5,000 of
    # StackProf's a version: enough to tell a few percent apart).
    PROFILE_SAMPLES = 500
    # The fewest seconds that a version may take over again what a worker
    # of the other's was asked before it failed (see #runs?).
    REPLAY = 10.0

    # Its workers start at once, each with its resources (a database
    # server takes seconds), and stop at once. +sides+ are the versions as
    # the run prepared them (Runner#prepare), by name. Past +deadline+ (a
    # monotonic clock's time: the run's time limit), it takes no sample:
    # a measurement still going then stops, with TimeUp, so a benchmark
    # that takes hours (an iteration of seconds, on a busy runner) can't
    # keep the run going hours past its limit. +judging+ says how it
    # judges a benchmark (see Judging).
    def initialize(config, settings, sides, processes: settings.processes, deadline: Float::INFINITY, judging: Judging::DUEL, measuring: Measuring::DUEL)
      @id = Lane.next_id
      @deadline = deadline
      @judging = judging
      @measuring = measuring
      @dir = Lane.tmpdir
      @resources = []
      @workers = []
      @lock = Mutex.new
      @asked = {}
      @config = config
      @settings = settings
      @sides = sides
      # (The baseline's first, however the run gave them.)
      names = (Side::LABELS.keys & sides.keys) | sides.keys
      workers = names.product(Array.new(processes) { |i| i }) #: Array[[String, Integer]]
      started = in_parallel(workers) { |side, index| spawn(side, index) }
      @by_side = names.zip(started.each_slice(processes)).to_h #: Hash[String, Array[WorkerProcess]]
      @bases, @candidates = @by_side.values #: [Array[WorkerProcess], Array[WorkerProcess]]
      @profiler = @candidates.first.profiler
      # (One version may be on JRuby, and the other on a CRuby with a JIT on.)
      @warm = settings.warm || [EngineDefaults.for(*sides.each_value.map(&:engine)).warm, (CRUBY_JIT_WARM if started.any?(&:jit))].compact.max
      check_builds
      @compared = 0
      @watch = MemoryWatch.new(started, limit: settings.most_memory&.div(settings.jobs), jobs: settings.jobs)
      opened = true
    ensure
      # (An ensure, not a rescue: a thread killed as the lane opens, see
      # Runner#measure_all, raises nothing. Unset, opened is nil, which
      # Steep can't tell.)
      stop unless opened # steep:ignore FallbackAny
    end

    # How many benchmarks it has started to measure (see #compare).
    attr_reader :compared

    @ids = 0
    @ids_lock = Mutex.new

    # A number of its own for each lane, from 1: what tells one lane's
    # workers from another's (see Result#processes).
    # mutant:disable -- CRuby doesn't switch threads in the middle of += on an Integer, and JRuby can
    def self.next_id = @ids_lock.synchronize { @ids += 1 }

    # Whether +processes+ workers of each version are enough for a
    # +confidence+ interval over them (see Stats.shift_rank): 5 at 99%.
    def self.by_process?(processes, confidence) = !Stats.shift_rank(processes, processes, confidence).nil?

    # A directory for a lane's sockets, short as a Unix socket's path must
    # be (see .short_tmp).
    def self.tmpdir = Dir.mktmpdir("duel", short_tmp)

    # Copies each native extension in +root+'s lib/ (a file with the
    # platform's extension for them, DLEXT: .so, or .bundle on macOS) to
    # +dir+, as it is in lib/, and returns +dir+, or nil where there's
    # none. Each worker loads copies of its own (see Config#load_into):
    # the very same code runs some percent faster or slower as the pages
    # of the file it's loaded from happen to sit in memory, for every
    # process that loads that file, for as long as the file is cached.
    # Identical code on a GitHub-hosted runner measured 5% slower in
    # every one of one version's workers, until the files were swapped,
    # when the other's were. A file of each worker's own makes one bad
    # placement one worker's, which the interval over the workers allows
    # for, not a version's.
    def self.copy_native(root, dir)
      lib = File.join(root, "lib")
      files = Dir.glob("**/*.#{RbConfig::CONFIG.fetch("DLEXT")}", base: lib)
      return if files.empty?

      files.each do |path|
        copy = File.join(dir, path)
        FileUtils.mkdir_p(File.dirname(copy))
        FileUtils.cp(File.join(lib, path), copy)
      end
      dir
    end

    # The longest +tmpdir+ a lane's directory goes in: a resource's socket
    # there (Resource#path) must stay within a Unix socket path's 104 bytes.
    SHORT = 40

    # Where lanes' directories go: +tmpdir+ (TMPDIR) if it's that short,
    # else /tmp (macOS's TMPDIR is long). Windows has no /tmp, so its own
    # TMP, however long.
    def self.short_tmp(tmpdir = Dir.tmpdir, windows: Platform::WINDOWS) = (windows || tmpdir.size <= SHORT) ? tmpdir : "/tmp"

    # Opens a lane, yields it and always closes it.
    def self.open(config, settings, sides, processes: settings.processes, deadline: Float::INFINITY, judging: Judging::DUEL, measuring: Measuring::DUEL)
      # @type var lane: Lane
      lane = new(config, settings, sides, processes:, deadline:, judging:, measuring:)
      yield lane
    ensure
      lane&.stop
    end

    def benchmarks = @candidates.first.benchmarks

    # The names of those that each version's workers defined, by version.
    def defines = firsts.transform_values { |worker| worker.benchmarks.keys }

    # The names of those that only one version's workers defined, by the
    # version that did.
    def only_on = defines.to_h { |side, names| [side, names - defines.except(side).values.flatten] }

    # The files of benchmarks that each version's workers went on without,
    # with why (see Worker.load_files), by version.
    def broken = firsts.transform_values(&:broken)

    # What the DSL methods recorded as the workers loaded their files
    # (see Duel.record), by key.
    def records = @candidates.first.records

    # The Ruby each version runs on (RUBY_DESCRIPTION), by version.
    def rubies = firsts.transform_values(&:description)

    # Stops its workers, then their resources: each worker's last first
    # (one may need another), the workers' at once.
    def stop
      in_parallel(@workers) { |worker| worker.stop }
      in_parallel(@resources.group_by(&:name).values) { |resources| resources.reverse_each(&:stop) }
      FileUtils.rm_rf(@dir)
    end

    # Measures one benchmark on both versions, and returns its Result. (A
    # process benchmark's workers have nothing to set up: its samples are
    # processes of their own.)
    def compare(name)
      result = Result.new(name)
      started = monotonic
      @compared += 1
      @asked = {}
      if process_of(name)
        measure_process(name, result)
      else
        set_up(name, result)
        return result if result.skipped

        tearing_down(every_worker, name) { measure(name, result) }
      end
      result.seconds = monotonic - started
      result
    rescue Failed => e
      raise unless @judging.tries_each?

      label, failed, others = failed_in(e) || raise
      asked = @asked.values_at(label, Side::LABELS.fetch(failed)).compact.first || [[["sample", {n: 1, runs: 1, count: false}], 1]]
      raise unless runs?(others, name, asked)
      # (A process that then runs where it failed fails at random, and may
      # on either. A worker that failed may have crashed, so isn't asked.)
      raise if process_of(name) && runs?((failed == "baseline") ? @bases : @candidates, name, asked)

      Result.new(name).tap do |result|
        result.unable = failed
        result.error = e.message
      end
    end

    # Profiles of the benchmark on each version (+n+ iterations a
    # sample): {"baseline" =>, "candidate" =>}, or nil without StackProf.
    # None past the deadline (see #initialize): TimeUp.
    def profile(name, n)
      return unless @profiler
      on_time

      sides = firsts
      tearing_down(sides.values, name) do
        sides.each_value { |worker| worker.request("setup", name) }
        sides.transform_values { |worker| worker.request("profile", name, n: n, runs: PROFILE_SAMPLES) }
      end
    end

    private

    # The label of the worker that +error+ is of (it starts with it), its
    # version, and the other's workers, or nil where it's no worker's.
    # (One of its own, for peak memory, is no longer among the lane's.)
    def failed_in(error)
      found = error.message.match(/\A((\w+)-\d+)[ :]/) or return
      label, named = found.captures #: [String, String]
      case Side::LABELS.key(named)
      when "baseline" then [label, "baseline", @candidates]
      when "candidate" then [label, "candidate", @bases]
      end
    end

    # Whether +workers+, a version's, run +name+, which failed on the
    # other: all that was +asked+ of the worker that it failed in, or of a
    # process benchmark, every run of that version's, in the first of
    # them, once every one has let go of what it set up. (It may fail only
    # once it has run for a while, on either.) A worker warms up for a
    # time, not a number of samples, and one on a Ruby many times slower
    # would take many times as long over as many. So it has as long as a
    # warm-up (@warm), or REPLAY, and past that, each request is made once.
    # (A process benchmark has no warm-up: the other ran as many already.)
    def runs?(workers, name, asked)
      process = process_of(name)
      worker = workers.first #: WorkerProcess
      if process
        asked.sum { |_, times| times }.times do
          on_time
          worker.run(process)
        end
      else
        workers.each { |each| let_go(each, name) }
        worker.request("setup", name)
        replay_until = monotonic + [@warm, REPLAY].max
        asked.each do |(op, args), times|
          times.times do |i|
            break if i.positive? && monotonic > replay_until

            on_time
            worker.request(op, name, **args)
          end
        end
        worker.request("teardown", name)
      end
      true
    rescue Failed
      false
    end

    # A sample of +name+ from +worker+ (see WorkerProcess#sample).
    def sample(worker, name, n, runs: 1, count: false) = ask(worker, "sample", name, n:, runs:, count:)

    # What +worker+ replies to +op+ of +name+, with +args+, noted as asked
    # of it (see #runs?): once, with how many times in a row, as a warm-up
    # asks for the same sample over and over. The memory it takes is
    # watched, after each sample and as a long one goes on (see
    # MemoryWatch): past what it may take, the worker is killed, as it may
    # still be at it.
    def ask(worker, op, name, **args)
      note(worker.label, op, args)
      reply = worker.request(op, name, **args) { @watch.check(worker) }
      @watch.check(worker)
      reply
    rescue TooMuchMemory
      worker.kill
      raise
    end

    # A run of +process+ by +worker+ (see WorkerProcess#run), noted under
    # its version's label: its runs share all but the worker that starts
    # them, which does nothing else.
    def run_process(worker, process)
      note(worker.label.partition("-").first, "run", {})
      worker.run(process)
    end

    # Notes +op+, with +args+, as asked of +label+.
    def note(label, op, args)
      noted = @lock.synchronize { @asked[label] ||= [] }
      request = [op, args] #: [String, Hash[Symbol, Integer | bool]]
      noted << [request, 0] unless noted.last&.first == request
      noted.fetch(-1)[1] += 1
    end

    # Tears +name+ down in +worker+, if it's set up there.
    def let_go(worker, name)
      worker.request("teardown", name)
    rescue Failed
      nil
    end

    # What the block returns, once +name+ is torn down in +workers+. Where
    # it fails, that's what is raised, whatever tearing down does: a worker
    # that's gone can't. (An ensure would tear down too where this thread
    # is killed, by Ctrl-C, or a cancelled job's SIGTERM: see
    # Runner#measure_all. Then a worker may still be taking a sample, and
    # its lane is stopped next anyway: a teardown would wait for the sample
    # to end, and take its reply for the teardown's.)
    def tearing_down(workers, name)
      done = yield
      workers.each { |worker| worker.request("teardown", name) }
      done
    rescue
      workers.each { |worker| let_go(worker, name) }
      raise
    end

    # How a benchmark runs as a process of its own, or nil where it's no
    # process benchmark.
    def process_of(name) = benchmarks.fetch(name).fetch("process")

    # Each version's first worker, by version.
    def firsts = @by_side.transform_values(&:first)

    # A worker of +side+, with its own resources, and its version's Ruby
    # and environment, collecting garbage as +gc+ (Config#gc) says. With
    # +flags+, its Ruby (CRuby) has those options too.
    def spawn(side, index, gc: @config.gc, flags: nil)
      version = @sides.fetch(side)
      label = "#{version.label}-#{index + 1}"
      env = Resource.prepare(@config.prepares.fetch(:worker), File.join(@dir, label), label, version.root, env: version.env,
        ruby: version.ruby, timeout: @settings.timeout, cache: @config.cache) { |resource| keep(@resources, resource) }
      env = version.with_options(env)
      env = Runtime.adding(env, "RUBYOPT", flags, inherited: ENV) if flags
      copies = Lane.copy_native(version.root, File.join(@dir, "#{label}.native")) if version.engine == "ruby"
      env = env.merge(Config::NATIVE_COPIES => copies) if copies
      worker = begin
        WorkerProcess.new(label, version.root, @sides.fetch("candidate", version).root, @dir,
          config_path: @settings.config_path, env: env, timeout: @settings.timeout, ruby: version.ruby, engine: version.engine,
          gc: gc, gems: version.runtime&.gems(@config.root)&.first || [])
      rescue Failed => e
        raise Failed, [e, version.runtime&.bundled].compact.join(". ")
      end
      keep(@workers, worker)
      check_jit(side, worker, env, version.engine)
      worker
    end

    # Fails where +env+, +worker+'s (over the runner's own), turns one of
    # CRuby's JITs on (see JIT_VARIABLES) and +worker+ doesn't run it: its
    # benchmarks would be measured without it, and nothing would say so.
    # A CRuby without the JIT ignores its variable, as one before 4.0, or
    # built without ZJIT, does RUBY_ZJIT_ENABLE, and so do JRuby and
    # TruffleRuby, whose JIT is their own.
    #
    # And fails where its version's runtime asks for a JIT, or for none (see
    # Runtime), and +worker+ runs another, which a prepare block, or the
    # code as it loaded, turned on, say.
    def check_jit(side, worker, env, engine)
      runtime = @sides.fetch(side).runtime
      on = worker.jit
      if on && runtime&.jit && !runtime.jit.to_s.eql?(on)
        chosen = runtime.jit #: Symbol
        asked = (chosen == :none) ? "no JIT" : chosen.upcase
        raise Failed, "the #{side}'s workers run #{on.upcase}, and the runtime #{runtime.name} asks for #{asked}: something turned " \
          "#{on.upcase} on, such as RUBYOPT, a prepare block, or the code as it loaded"
      end

      jit, variable = JIT_VARIABLES.find { |_, name| JIT_ON.include?(env.fetch(name) { ENV[name] }) }
      return if jit.nil? || worker.jit == jit

      asked = jit.upcase
      why = if engine == "ruby"
        (jit == "zjit") ? "a Ruby before 4.0, or one built without ZJIT, ignores RUBY_ZJIT_ENABLE" : "a Ruby built without YJIT ignores RUBY_YJIT_ENABLE"
      else
        "#{asked} is CRuby's, and #{engine} has a JIT of its own: unset #{variable} for it"
      end
      raise Failed, "the #{side}'s workers run #{worker.jit&.upcase || "no JIT"}, not #{asked} as #{variable} asks, on " \
        "#{worker.description}: #{why}"
    end

    # Fails if a version's workers loaded a native extension that isn't a
    # build of its own: one in the other version's tree, or one where the
    # other version loaded the same from its own tree (an installed gem's,
    # say). A checkout without a build of its own (see Config#build)
    # quietly loads whichever build it finds, and the comparison wouldn't
    # be of its code. An installed gem's extension (in the directories
    # gems are installed in, by the worker that loaded it) is in no
    # version's tree, even in a bundle there (vendor/bundle, say, which
    # both versions may load from). And fails if a version's workers
    # loaded one twice (see Worker.twice): the candidate's, that something
    # required before Duel loaded the version, and then its own over it.
    # And fails if the baseline's loaded a Ruby file of the candidate's lib/
    # (see Worker.foreign), as its own code would run the candidate's.
    def check_builds
      workers = firsts
      workers.each do |side, worker|
        worker.twice.each do |feature, paths|
          raise Failed, "the #{side} loaded #{feature} twice, from #{paths.join(" and ")}: something required it before " \
            "Duel loaded the #{side}, and both stay loaded. Require what loads it in a block that runs once the version " \
            "has loaded (c.in_worker, in .duel.rb), not as .duel.rb or a plugin loads"
        end
        worker.foreign.first&.then do |path|
          raise Failed, "the #{side} loaded #{path}, a file of the candidate's lib/, so it ran the candidate's code, not its own: " \
            "something loaded it by its path, such as require_relative in a file of benchmarks. Load the library by its " \
            "name (require \"my_gem\") instead, so that each version loads its own"
        end
        theirs = workers.flat_map { |other, w| w.extensions.select { |_, path| inside?(path, other, w) }.keys }
        worker.extensions.each do |feature, path|
          next if inside?(path, side, worker) || !(workers.any? { |other, _| inside?(path, other, worker) } || theirs.include?(feature))

          raise Failed, "the #{side} loaded #{path}, not a build of its own: #{feature} isn't built in " \
            "#{@sides.fetch(side).root}. Set c.build in .duel.rb to build each version (by default, it's " \
            "`bundle exec rake compile` for a project with ext/ and a Rakefile)"
        end
      end
    end

    # Whether +path+ (a real path, that +worker+ loaded) is in +side+'s
    # tree, and not in an installed gem (in +worker+'s gem directories).
    def inside?(path, side, worker)
      root = @sides.fetch(side).root
      path.start_with?(File.join(File.exist?(root) ? File.realpath(root) : root, "")) &&
        worker.gem_dirs.none? { |dir| path.start_with?(dir) }
    end

    # Adds +item+ to +list+, from a thread of its own (see #in_parallel).
    # mutant:disable -- CRuby's Array#<< is atomic anyway, and JRuby's isn't
    def keep(list, item) = @lock.synchronize { list << item }

    # The workers that measure a benchmark, by their version, the
    # baseline's first.
    def taking_part = @by_side

    # Each version's workers, the baseline's first.
    def every_worker = taking_part.values.flatten

    # Sets the benchmark up in every worker, the first candidate first (a
    # benchmark that fails there is broken) and the first baseline next
    # (one that fails there is new, and skipped, where the lane's
    # judging says so: see Judging#new_on_baseline?), then the rest at
    # once.
    def set_up(name, result)
      @candidates.first.request("setup", name)
      begin
        @bases.first.request("setup", name)
      rescue Failed => e
        @candidates.first.request("teardown", name)
        raise unless @judging.new_on_baseline?(benchmarks.fetch(name))

        result.skipped = "not on the baseline (#{e.message.lines.first.chomp})"
        return
      end
      in_parallel(@bases.drop(1) + @candidates.drop(1)) { |worker| worker.request("setup", name) }
    end

    # What's measured: timed metrics' measures are in a sample's "timed",
    # counted ones' in its "counted".
    def metrics = @candidates.first.metrics

    # Whether workers start (and stop) at once: not on TruffleRuby, whose
    # Process.spawn, closing other descriptors (see WorkerProcess), fails
    # when another thread closes one meanwhile.
    PARALLEL = RUBY_ENGINE != "truffleruby"

    # What the block returns for each item, each on a thread of its own
    # (one after another, unless PARALLEL). Every one finishes before the
    # first that failed, if any, raises.
    def in_parallel(items, &)
      return items.map(&) unless PARALLEL

      # (Each thread returns what it raised, so that joining it raises
      # nothing of its own, and what does is the calling thread's: Ctrl-C,
      # or a cancelled job's SIGTERM, which must stop the run at once, not
      # be replaced by what a thread that had already failed raised.)
      threads = items.map do |item|
        Thread.new do
          [true, yield(item)]
        rescue Exception => e # rubocop:disable Lint/RescueException
          [false, e]
        end
      end
      begin
        threads.each(&:join)
      ensure
        # (Where the calling thread is killed, say as its lane opens, or
        # interrupted, its threads end first, so that what they started is
        # kept for #stop. Otherwise they've all ended already.)
        threads.each(&:kill).each(&:join)
      end
      threads.map do |thread|
        done, value = thread.value
        raise value unless done

        value
      end
    end

    def measure(name, result)
      judge = benchmarks.fetch(name).fetch("judge")
      counts = @judging.counts?
      unless judge.include?("timed")
        result.n = COUNTS_ONLY
        count(name, COUNTS_ONLY, result) if counts
        return
      end

      target = @measuring.sample_ns(benchmarks.fetch(name))
      n = calibrate(name, target, 1)
      warm(name, n)
      n = calibrate(name, target, n) if @warm.positive? # it may have got faster
      floors = warm_up_pairs(name, n)
      # (It got faster still, a JIT got to it, say: sized again, unless
      # what it allocates holds it there.)
      if below_cpu_floor?(floors) && (sized = calibrate(name, target, n)) > n
        n = sized
        floors = warm_up_pairs(name, n)
      end
      timeable!(floors, n)
      result.n = n
      peak_memory(name, n, result) if counts && judge.include?("peak_memory")
      judge(name, n, floors, result)
      # (Counted once it's timed: on JRuby, the bytes a benchmark allocates
      # can fall as its JIT compiles it, so a count right after a short
      # warm-up could find one version's workers further along than the
      # other's.)
      count(name, n, result) if counts && judge.include?("counted")
    end

    # A process benchmark's samples (see DSL#duel_process): each the
    # fastest of a few fresh processes (see #pair and #process_runs), as
    # its one iteration, paired as any other's, after PROCESS_WARMUP pairs
    # (the first runs read files the disk's cache hasn't yet), and each
    # version's least peak memory, where it can be told. One that reports
    # its own CPU time (see ProcessSample::REPORT) fails if both versions
    # report less than is judged: left unjudged, it would pass whichever
    # is faster, and it has likely reported it in another unit.
    def measure_process(name, result)
      @peaks = taking_part.transform_values { [] }
      result.n = 1
      floors = Array.new(PROCESS_WARMUP) { |i| pair(name, 1, i) }
      # (A process benchmark's.)
      process = process_of(name) #: Definition::process
      if process["reported"] && below_cpu_floor?(floors)
        raise Failed, "both versions reported too little CPU time to be judged (under #{cpu_spec.fetch("floor").fdiv(1_000_000)}ms): " \
          "write it to the file #{ProcessSample::REPORT} names in nanoseconds, and measure more work if it is"
      end
      judge(name, process.fetch("runs") || process_runs(floors), floors, result)
      return if @peaks.values.flatten.include?(nil)

      # (Each told, so each least is.)
      least = @peaks.transform_values(&:min) #: Hash[String, Integer]
      result.memory = least
    end

    # The runs a process benchmark's sample takes, by its warm-up's
    # samples (+floors+, of a run each): as many as take
    # PROCESS_SAMPLE_NS of CPU time on the slower version, up to
    # PROCESS_RUNS, and one at least. (The whole process's, even if it
    # reports its own: what it leaves out takes as long.) A short process varies the most, and
    # the fastest of a few is steadier, but a long one's pairs take long
    # enough as they are.
    def process_runs(floors)
      longest = floors.flatten.map { |sample| sample.fetch("taken") }.max #: Integer
      # (Any number, for one that took none at all.)
      PROCESS_SAMPLE_NS.fdiv(longest).clamp(1, PROCESS_RUNS).floor
    end

    # Every worker runs the benchmark a few times, and then, all at once
    # (none of it is measured, so they needn't take turns), for the
    # seconds --warm says (Settings#warm), or else until it's steady (see
    # #steady), for the versions' Rubies' seconds at most (see
    # EngineDefaults), or CRUBY_JIT_WARM's. Not
    # past the deadline (see #initialize): it ends there, with TimeUp.
    def warm(name, n)
      warm_until = [monotonic + @warm, @deadline].min
      in_parallel(every_worker) do |worker|
        2.times { sample(worker, name, n) }
        if @settings.warm
          sample(worker, name, n) until monotonic > warm_until
        else
          steady(worker, name, n, warm_until)
        end
      end
      on_time if warm_until == @deadline
    end

    # A worker's warm-up ends once STEADY_WINDOWS windows of STEADY
    # seconds in a row each have a median of its samples no faster, by
    # STEADY_GAIN, than the last window that was (so code that creeps
    # faster by less a window isn't steady): a JIT has compiled what it
    # will. (Not once its fastest sample stops getting
    # faster: the more samples, the faster the fastest of them, by
    # chance. And not once one window is no faster: a pause, a collection
    # say, can slow one.) A small library's code is steady in a few
    # seconds, where a big app's JIT keeps compiling, for up to the
    # warm-up's seconds.
    STEADY = 0.5
    STEADY_GAIN = 0.01
    STEADY_WINDOWS = 3

    # Samples +worker+ (+n+ iterations each), STEADY seconds at a time,
    # until it's steady, or it's +warm_until+.
    def steady(worker, name, n, warm_until)
      settle do
        window, now = window(worker, name, n, warm_until)
        Stats.median(window) unless now > warm_until
      end
    end

    # Takes windows until they're steady: the block takes one, and returns
    # its samples' median, or nil once it's out of time. Returns whether
    # they got steady.
    def settle
      fastest = yield or return false
      calm = 0
      loop do
        median = yield or return false
        if median > fastest * (1 - STEADY_GAIN)
          calm += 1
          return true if calm == STEADY_WINDOWS
        else
          calm = 0
          fastest = median
        end
      end
    end

    # STEADY seconds of +worker+'s samples' CPU time (a sample at least),
    # or until +warm_until+, and when they ended.
    def window(worker, name, n, warm_until)
      window_until = monotonic + STEADY
      samples = [] #: Array[Metric::value]
      loop do
        # (A sample of cases by its geometric mean, not its quickest case,
        # as #above_floors? reads it: what's steady is what's judged.)
        samples << sample(worker, name, n).fetch("timed").fetch("cpu")
        now = monotonic
        return [samples, now] if now > window_until || now > warm_until
      end
    end

    # Takes pairs until every timed metric worth judging (measured on
    # both versions in the warm-up, and above its floors on either: one
    # that rises from next to nothing is judged too) is decided, or the
    # most pairs run out (see Measuring: a measuring that doesn't settle
    # takes them all): each decided at the end of a round of STEP pairs,
    # and each interval over the pairs. That's for a process benchmark, or
    # too few workers for an interval over them: otherwise, see
    # #judge_processes. A process benchmark's pairs take a process each,
    # so it's decided not slower (Result::CLEARED) after any pair too.
    # That can only stop it before it would have been found slower, never
    # make it slower: it's found slower only at the end of a round, as any
    # benchmark is.
    def judge(name, n, floors, result)
      measured = metrics.select do |spec|
        floors.flatten.all? { |sample| sample.fetch("timed").key?(spec.fetch("name")) } &&
          above_floors?(floors, spec)
      end
      benchmark = benchmarks.fetch(name)
      judged = @judging.metrics(benchmark, measured)
      settle = @measuring.settle?(benchmark)
      return judge_processes(name, n, judged, result, settle) if by_process?(name)

      # @type var raw: Hash[String, Array[[Metric::value, Metric::value]]]
      raw = judged.to_h { |spec| [spec.fetch("name"), []] }
      # (Each sample of cases' slowest case: see Worker.mean_of.)
      # @type var longest: Hash[String, Array[[Metric::value, Metric::value]]]
      longest = judged.to_h { |spec| [spec.fetch("name"), []] }
      pending = judged.dup
      every = process_of(name)
      (0...@measuring.most_pairs(benchmark, by_process: false)).each do |i|
        break if pending.empty?

        base, candidate = pair(name, n, i) #: [WorkerProcess::reply, WorkerProcess::reply]
        result.note(base, candidate)
        result.keep(base, candidate)
        raw.each { |metric, pairs| pairs << [base.fetch("timed").fetch(metric), candidate.fetch("timed").fetch(metric)] }
        if base.key?("longest")
          longest.each { |metric, pairs| pairs << [base.fetch("longest").fetch(metric), candidate.fetch("longest").fetch(metric)] }
        end
        round = ((i + 1) % STEP).zero?
        next unless settle
        next unless round || every

        pending.reject! { |spec| decided?(verdict(ratios(raw.fetch(spec.fetch("name"))), spec), round) }
      end
      judged.each do |spec|
        result.timed[spec.fetch("name")] = timed_over_pairs(raw.fetch(spec.fetch("name")), spec)
        each = longest.fetch(spec.fetch("name"))
        next if each.empty?

        longest_medians = each.transpose.map { |values| Stats.median(values) }
        result.timed.fetch(spec.fetch("name"))["longest"] = {"baseline" => longest_medians.fetch(0), "candidate" => longest_medians.fetch(1)}
      end
    end

    # What a timed metric (its +spec+) measured over +pairs+, and its
    # verdict, as Result#timed has it.
    def timed_over_pairs(pairs, spec)
      list = ratios(pairs)
      medians = pairs.transpose.map { |values| Stats.median(values) }
      {"median" => Stats.median(list), "limit" => limit(spec), "across" => spec.fetch("across"),
       "unit" => spec.fetch("unit"), "plural" => spec.fetch("plural"),
       "interval" => Stats.median_interval(list, @settings.confidence),
       "pairs" => list.size, "verdict" => verdict(list, spec).to_s,
       "baseline" => medians.fetch(0), "candidate" => medians.fetch(1)}
    end

    # What a timed metric (its +spec+) measured over workers, of whose
    # medians +each+ has every one, by version, from +pairs+ pairs in all,
    # and its verdict, as Result#timed has it.
    def timed_over_workers(each, spec, pairs)
      bases, candidates = clamped(each)
      {"median" => Stats.shift(bases, candidates), "limit" => limit(spec), "across" => spec.fetch("across"),
       "unit" => spec.fetch("unit"), "plural" => spec.fetch("plural"),
       "interval" => Stats.shift_interval(bases, candidates, @settings.confidence),
       "pairs" => pairs, "processes" => bases.size, "verdict" => process_verdict(each, spec).to_s,
       "baseline" => Stats.median(each.fetch("baseline")), "candidate" => Stats.median(each.fetch("candidate"))}
    end

    # Whether a benchmark's timings are judged by process (see
    # #judge_processes): unless it's a process benchmark (each of its
    # samples is a fresh process already, so its pairs are independent),
    # or there are too few workers of each version for an interval over
    # them (see #enough_workers?).
    def by_process?(name) = !process_of(name) && enough_workers?

    # Whether there are workers enough of each version for an interval
    # over them (Lane.by_process?): then timings and counts alike are
    # judged by process.
    def enough_workers? = Lane.by_process?(@bases.size, @settings.confidence)

    # Takes rounds of pairs, each a sample from every worker of each
    # version (the baseline's in order, paired with the candidate's in
    # turn: each round pairs each with another), until every timed metric
    # judged (see #judge) is decided, from the second round on, or
    # #rounds run out. Each worker's median is a sample, and the interval
    # is over workers (Stats.shift_interval): where a process's luck
    # makes it faster or slower than another for its whole life (where
    # things landed in its memory, or what a JIT compiled), the interval
    # is as wide as that makes it. An interval over pairs would be as
    # narrow as if every pair had processes of its own. Each worker's
    # medians are kept, by metric, for across the board (Result#processes).
    def judge_processes(name, n, judged, result, settle)
      k = @bases.size
      # @type var values: Hash[String, Hash[String, Array[Array[Metric::value]]]]
      values = judged.to_h { |spec| [spec.fetch("name"), {"baseline" => Array.new(k) { [] }, "candidate" => Array.new(k) { [] }}] }
      # (Each sample of cases' slowest case: see Worker.mean_of.)
      # @type var longest: Hash[String, Hash[String, Array[Array[Metric::value]]]]
      longest = judged.to_h { |spec| [spec.fetch("name"), {"baseline" => Array.new(k) { [] }, "candidate" => Array.new(k) { [] }}] }
      pending = judged.dup
      pairs = 0
      rounds(k, @measuring.most_pairs(benchmarks.fetch(name), by_process: true)).times do |round|
        break if pending.empty?

        in_round(name, n, round) do |i, j, base, candidate|
          result.note(base, candidate)
          result.keep(base, candidate)
          values.each do |metric, sides|
            sides.fetch("baseline").fetch(i) << base.fetch("timed").fetch(metric)
            sides.fetch("candidate").fetch(j) << candidate.fetch("timed").fetch(metric)
          end
          if base.key?("longest")
            longest.each do |metric, sides|
              sides.fetch("baseline").fetch(i) << base.fetch("longest").fetch(metric)
              sides.fetch("candidate").fetch(j) << candidate.fetch("longest").fetch(metric)
            end
          end
          pairs += 1
        end
        next if !settle || round + 1 < MIN_ROUNDS

        pending.reject! { |spec| decided?(process_verdict(medians(values.fetch(spec.fetch("name"))), spec), true) }
      end
      judged.each do |spec|
        metric = spec.fetch("name")
        each = medians(values.fetch(metric))
        result.timed[metric] = timed_over_workers(each, spec, pairs)
        result.processes[metric] = {"lane" => @id, "baseline" => each.fetch("baseline"), "candidate" => each.fetch("candidate")}
        sides = longest.fetch(metric)
        next if sides.fetch("baseline").flatten.empty?

        longest_medians = medians(sides)
        result.timed.fetch(metric)["longest"] = {"baseline" => Stats.median(longest_medians.fetch("baseline")),
                                                 "candidate" => Stats.median(longest_medians.fetch("candidate"))}
      end
    end

    # The most rounds of +k+ workers' pairs: as many as make +most+ pairs
    # (see Measuring#most_pairs), and MIN_ROUNDS at least.
    def rounds(k, most) = [most / k, MIN_ROUNDS].max

    # Each worker's median, by version, of +values+ (each worker's
    # measures, by version).
    def medians(values) = values.transform_values { |lists| lists.map { |list| Stats.median(list) } }

    # The baseline's medians (of +each+) at least 1, as the ratio's
    # denominator (so a ratio to nothing is one to 1, as a pair's is),
    # and the candidate's.
    def clamped(each) = [each.fetch("baseline").map { |value| [value, 1].max }, each.fetch("candidate")]

    def process_verdict(each, spec)
      bases, candidates = clamped(each)
      Stats.decide(Stats.shift_interval(bases, candidates, @settings.confidence), limit(spec))
    end

    # Whether both versions' CPU time in +floors+ is below its floor: then
    # it wouldn't be judged at all.
    def below_cpu_floor?(floors) = !above_floors?(floors, cpu_spec)

    # Fails a sample of cases (see Worker.mean_of) whose quickest case is
    # below CPU time's floors in +floors+ where its geometric mean isn't:
    # its other cases hold it to +n+ iterations (see #most_for_cases and
    # #most_iterations), too few to time its quickest. Left unjudged, it
    # would pass as not timed, as duel-rank's pair would, whichever entry
    # is faster.
    def timeable!(floors, n)
      # (A sample without cases, below them, is below them by its mean: it
      # has no other.)
      return unless below_cpu_floor?(floors) && above_floors?(floors, cpu_spec, least: false)

      raise Failed, "its quickest case takes too little CPU time to be timed, in samples its other cases hold to n=#{n}: " \
        "give it cases whose times are closer"
    end

    def cpu_spec = metrics.find { |spec| spec.fetch("name") == "cpu" } #: Metric::spec

    # Whether either version's samples in +floors+ (its timed measures)
    # are above +spec+'s floors (the median): its own, and its share of
    # CPU time. A sample of cases is above them by its quickest case, so
    # that each is (see Worker.mean_of), unless +least+ is false: then by
    # its geometric mean.
    def above_floors?(floors, spec, least: true)
      floors.transpose.any? do |side|
        samples = side.map { |sample| (sample["least"] if least) || sample.fetch("timed") }
        values = samples.map { |sample| sample.fetch(spec.fetch("name")) }
        cpu = samples.map { |sample| sample.fetch("cpu") }
        median = Stats.median(values)
        median >= spec.fetch("floor") && median * spec.fetch("unit_ns") >= spec.fetch("cpu_floor") * Stats.median(cpu)
      end
    end

    # Each of +pairs+' ratio: the candidate's value over the baseline's
    # (at least 1).
    def ratios(pairs) = pairs.map { |base, candidate| candidate.fdiv([base, 1].max) }

    def limit(spec) = spec.fetch("limit") || @settings.limit

    # The verdicts that decide a measure at the end of a round (see
    # #judge), and after any other pair: only those that clear it.
    DECISIVE = {true => [:slower, :faster, :same], false => [:faster, :same]}.freeze #: Hash[bool, Array[Stats::verdict]]

    # Whether +verdict+ decides a measure, at the end of a +round+ or not.
    def decided?(verdict, round) = DECISIVE.fetch(round).include?(verdict)

    def verdict(ratios, spec) = Stats.verdict(ratios, limit: limit(spec), confidence: @settings.confidence)

    # The iterations per sample (from +n+ up) whose fastest run takes
    # about +target+ on the version that takes longer, by its largest
    # timed metric that sizes samples (CPU time does), found while warming
    # up (twice in a row: a cold run may look like enough), and that
    # allocate no more than HEAP_CAP a run on the version that allocates
    # more. Both versions run as many iterations, and given entries
    # they're different code (see DSL#duel's entry:): one may take or allocate many
    # times what the other does. A sample of cases takes no longer than
    # #most_for_cases allows.
    def calibrate(name, target, n)
      units = metrics.select { |spec| spec.fetch("size_samples") }.to_h { |spec| [spec.fetch("name"), spec.fetch("unit_ns")] }
      reached = 0
      until reached == 2
        samples = pair(name, n, 0, runs: 3)
        # (CPU time sizes samples, and is always measured. A sample of
        # cases is sized by its quickest case, so that each case's own
        # time, which its geometric mean is of, reaches +target+: see
        # Worker.mean_of.)
        work = samples.map { |sample| work_of(sample["least"] || sample.fetch("timed"), units) }.max #: Metric::value
        most = most_iterations(n, samples.map { |sample| sample.fetch("heap") }.max)
        totals = samples.filter_map { |sample| sample["total"] }
        most = [most, most_for_cases(n, totals.map { |total| work_of(total, units) }.max)].min unless totals.empty?
        if most <= n
          # (Finite, when it's at most n.)
          return most #: Integer
        end

        reached = (work >= target) ? reached + 1 : 0
        next unless reached.zero?

        # (An Integer: most is finite, or more.)
        n = [(n * (target * 1.2 / work).clamp(2, 100)).ceil, most].min #: Integer
      end
      n
    end

    # The largest of +timed+'s metrics that size samples, in nanoseconds
    # (by +units+, each metric's nanoseconds a unit).
    def work_of(timed, units) = units.filter_map { |metric, unit| timed[metric]&.*(unit) }.max #: Metric::value

    # The most iterations of a sample of cases that took +work+
    # nanoseconds in all, every case's, over +n+ (at least one): as many
    # as take CASES_SAMPLE_NS, and well within the timeout for a request
    # of RUNS runs. Sized by its quickest case alone, a sample would run
    # its slowest for as many times longer as the slowest is: one of 2 µs
    # and one of 50 ms would take minutes a sample, past the timeout.
    def most_for_cases(n, work)
      return Float::INFINITY unless work.positive?

      budget = [CASES_SAMPLE_NS, @settings.timeout * 1e9 / (RUNS * 4)].min
      [(n * budget / work).floor, 1].max
    end

    # The most iterations whose allocations fit HEAP_CAP, by +heap+ bytes
    # over +n+ (at least one, and any number when it allocated nothing).
    def most_iterations(n, heap)
      return Float::INFINITY unless heap.positive?

      [n * HEAP_CAP / heap, 1].max
    end

    # The warm-up's WARMUP pairs, of +n+ iterations each, the floors a
    # benchmark's measures are judged above (see #judge).
    def warm_up_pairs(name, n) = Array.new(WARMUP) { |i| pair(name, n, i) }

    # The +index+th pair: a sample (of +n+ iterations) from a baseline
    # worker and from a candidate worker, each pair of workers in turn,
    # baseline first on even pairs. A process benchmark's sample is the
    # fastest of +n+ runs (see #measure_process), the two versions' taking
    # turns: so interference, which only ever adds time, is mostly left
    # out, and weighs on both alike.
    def pair(name, n, index, runs: RUNS, count: false)
      k = @bases.size
      sampled(name, n, [@bases.fetch(index % k), @candidates.fetch((index + (index / k)) % k)], first: index, runs:, count:)
    end

    # Round +round+ of pairs taken by process (see #judge_processes and
    # #count_by_process): a sample from every baseline worker, the +i+th,
    # paired with the candidate's +j+th in turn (each round pairs each with
    # another), baseline first alternating by worker and by round. Yields
    # each pair's workers' indexes and samples.
    def in_round(name, n, round, runs: RUNS, count: false)
      k = @bases.size
      k.times do |i|
        j = (i + round) % k
        base, candidate = sampled(name, n, [@bases.fetch(i), @candidates.fetch(j)], first: i ^ round, runs:, count:)
        yield i, j, base, candidate
      end
    end

    # A sample (of +n+ iterations) from each of +workers+, one of every
    # version's (see #taking_part). They take turns at going first: the
    # +first+th does, counted round and round (so of two, the baseline's
    # where it's even: see #pair). None past the deadline (see
    # #initialize).
    def sampled(name, n, workers, first:, runs:, count:)
      on_time

      order = workers.rotate(first)
      process = process_of(name)
      replies = if process
        # (Each run of one version's next to one of the other's.)
        each_run = Array.new(n) { order.map { |worker| run_process(worker, process) } }
        fastest = order.zip(each_run.transpose).to_h do |worker, samples|
          # (Never nil: each worker in order has its runs.)
          ran = samples #: Array[ProcessSample::sampled]
          [worker, ProcessSample.fastest(ran)]
        end
        @peaks.each_value.zip(workers) { |peaks, worker| peaks << fastest.fetch(worker).fetch("peak") }
        fastest
      else
        order.to_h { |worker| [worker, sample(worker, name, n, runs: runs, count: count)] }
      end
      workers.map { |worker| replies.fetch(worker) }
    end

    # Each counted measure's fewest, on each version, over COUNTS pairs of
    # samples, and what its metric said of those samples.
    def count(name, n, result)
      return count_by_process(name, n, result) if enough_workers?

      samples = Array.new(counts) { |i| pair(name, n, i, runs: 1, count: true) }
      metrics.each do |spec|
        metric = spec.fetch("name")
        base, candidate = samples.transpose.map do |side|
          side.select { |sample| sample.fetch("counted").key?(metric) }.min_by { |sample| sample.fetch("counted").fetch(metric) }
        end
        next unless base && candidate

        result.counted[metric] = {"baseline" => base.fetch("counted").fetch(metric), "candidate" => candidate.fetch("counted").fetch(metric),
                                  "n" => n, "per_iteration" => spec.fetch("per_iteration"), "per_sample" => spec.fetch("per_sample"),
                                  "unit" => spec.fetch("unit"), "plural" => spec.fetch("plural")}
        result.note(base, candidate, metric)
      end
    end

    # Each counted measure, with workers enough for an interval over them
    # (see #judge_processes): each worker's fewest in COUNT_ROUNDS rounds
    # of a sample from every worker, and how much more the candidate's
    # are than the baseline's, at least (the low end of an interval for
    # it, Stats.difference_interval), which is what's judged (see
    # Result#worse). Where every worker's is the same, as CRuby's counts
    # of objects are, that's exactly how many more. Where they differ, as
    # JRuby's bytes do where one JVM's JIT does away with an allocation
    # and another's doesn't, it's as little as the workers can tell.
    # Each version's own is the median of its workers'.
    def count_by_process(name, n, result)
      # @type var fewest: Hash[String, Hash[String, Hash[Integer, Metric::value]]]
      fewest = Hash.new do |h, metric|
        none = {} #: Hash[Integer, Metric::value]
        h[metric] = {"baseline" => none, "candidate" => none.dup}
      end
      COUNT_ROUNDS.times do |round|
        in_round(name, n, round, runs: 1, count: true) do |i, j, base, candidate|
          fewest!(fewest, "baseline", i, base)
          fewest!(fewest, "candidate", j, candidate)
          # (What metrics said of its counts alone: a timing's is the timed
          # pairs'.)
          base.fetch("counted").each_key { |metric| result.note(base, candidate, metric) }
        end
      end
      metrics.each do |spec|
        metric = spec.fetch("name")
        next unless fewest.key?(metric)

        found = fewest.fetch(metric)
        bases = found.fetch("baseline").values
        candidates = found.fetch("candidate").values
        next if bases.empty? || candidates.empty?

        result.counted[metric] = {"baseline" => Stats.median(bases), "candidate" => Stats.median(candidates),
                                  "more" => Stats.difference_interval(bases, candidates, @settings.confidence)&.first,
                                  "n" => n, "per_iteration" => spec.fetch("per_iteration"), "per_sample" => spec.fetch("per_sample"),
                                  "unit" => spec.fetch("unit"), "plural" => spec.fetch("plural")}
      end
    end

    # Keeps each count of +sample+ (from +side+'s +worker+th worker) in
    # +fewest+, where it's that worker's fewest so far.
    def fewest!(fewest, side, worker, sample)
      sample.fetch("counted").each do |metric, value|
        least = fewest[metric].fetch(side)
        least[worker] = [least[worker], value].compact.min
      end
    end

    # The samples a count takes: JRUBY_COUNTS where a version is on JRuby,
    # or else COUNTS.
    def counts = (@sides.each_value.any? { |side| side.engine == "jruby" }) ? JRUBY_COUNTS : COUNTS

    # Each version's least peak memory over MEMORY_SAMPLES fresh workers
    # (a long-lived one has room left over from earlier work), turn about.
    # Fresh means no trial run either: the allocator keeps what that freed,
    # and the measured run would reuse it rather than grow.
    def peak_memory(name, n, result)
      return unless @candidates.first.memory

      # @type var peaks: Hash[String, Array[Integer]]
      peaks = {"baseline" => [], "candidate" => []}
      MEMORY_SAMPLES.times do |i|
        sides = i.even? ? %w[baseline candidate] : %w[candidate baseline]
        sides.each do |side|
          on_time
          peaks.fetch(side) << fresh(side) do |worker|
            worker.request("setup", name, trial: false)
            ask(worker, "memory", name, n: n).fetch("peak")
          end
        end
      end
      result.memory = peaks.transform_values(&:min)
    end

    # Yields a worker of +side+ of its own, set up for nothing yet, then
    # stops it and its resources. It collects garbage as it would with no
    # c.gc: what it's for is a benchmark's peak memory (see #peak_memory),
    # which a JRuby worker that never collects (c.gc = :off) would take
    # for every byte the benchmark allocated, as the collection it asks
    # for first (see Native::Memory.collect) would do nothing. (Unless
    # +gc+ is nil: then its Ruby starts as it would without Duel.) +flags+
    # are more options for it (see #spawn).
    def fresh(side, gc: :between_samples, flags: nil)
      # @type var workers: Integer
      # @type var resources: Integer
      workers = @workers.size
      resources = @resources.size
      worker = spawn(side, @workers.size, gc:, flags:)
      yield worker
    ensure
      @workers.pop(@workers.size - workers).each(&:stop)
      @resources.pop(@resources.size - resources).reverse_each(&:stop)
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # Fails, with TimeUp, past the deadline (see #initialize).
    def on_time
      raise TimeUp, "the run reached its time limit" if monotonic > @deadline
    end
  end
end
