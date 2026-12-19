# frozen_string_literal: true

require "etc"
require "fileutils"
require "rbconfig"
require_relative "../duel"
require_relative "across"
require_relative "lane"
require_relative "memory"
require_relative "message"
require_relative "profile"
require_relative "resource"
require_relative "result"
require_relative "rubies"

module Duel
  # What a run does by default for workers on one kind of Ruby: how long
  # they warm up at most (+warm+: see JIT_WARM), how many of each version
  # (+processes+: see PROCESSES), the CPUs for each lane of them
  # (+cpus_per_lane+: see CPUS_PER_LANE), and the seconds each may take to
  # answer (+timeout+: see TIMEOUT).
  # @api private
  EngineDefaults = Struct.new(:warm, :processes, :cpus_per_lane, :timeout)

  class EngineDefaults
    # CRuby's, and any other Ruby's that isn't a JVM.
    NATIVE = new(0.0, 12, 2, 60.0).freeze

    # JRuby's and TruffleRuby's.
    JVM = new(60.0, 8, 4, 300.0).freeze

    # The engines (RUBY_ENGINE) that are JVMs.
    JVMS = %w[jruby truffleruby].freeze

    # The defaults of a run whose workers are on +engines+: a JVM's where
    # any is one, as both versions' workers are as many, run at once, and
    # warm up for as long.
    def self.for(*engines) = engines.intersect?(JVMS) ? JVM : NATIVE

    # The benchmarks measured at once: a lane for every cpus_per_lane of
    # +cpus+, and one at least.
    def jobs(cpus = Etc.nprocessors) = [cpus / cpus_per_lane, 1].max
  end

  # (The constants below are the defaults on the runner's own Ruby, as
  # --help says them. A run whose versions are on others takes theirs:
  # see Runner#prepare.)

  # The most seconds each benchmark runs before it's measured, unless
  # --warm says: until each worker is steady (see Lane#steady), as long
  # as that takes. JRuby's and TruffleRuby's JITs keep compiling for
  # seconds, and some code is still several times faster at 5 than it
  # was, so they get up to a minute.
  # @api private
  JIT_WARM = EngineDefaults.for(RUBY_ENGINE).warm

  # The most seconds each benchmark runs before it's measured where a
  # worker has one of CRuby's JITs on, YJIT or ZJIT (an app may turn one
  # on as it boots, as Rails does YJIT), unless --warm says. Each compiles
  # a method after 30 calls (YJIT, in a big app, after 120), so a small
  # library's methods are compiled within the warm-up samples, but a big
  # app's take more calls than a slow benchmark's warm-up samples make.
  # @api private
  CRUBY_JIT_WARM = 10.0

  # CRuby's JITs, by the variable that turns each on in a worker, which
  # Ruby takes as on where it's one of JIT_ON. A worker whose environment
  # turns one on must run it (see Lane#check_jit).
  # @api private
  JIT_VARIABLES = {"yjit" => "RUBY_YJIT_ENABLE", "zjit" => "RUBY_ZJIT_ENABLE"}.freeze

  # The values of a JIT's variable that turn it on, as Ruby reads them
  # (exactly: TRUE or on doesn't).
  # @api private
  JIT_ON = %w[1 true yes].freeze

  # Worker processes of each version, by default: enough for an interval
  # over processes (see Lane#judge_processes), which takes 5 at 99%, and
  # more, as it narrows with each. JRuby's and TruffleRuby's are JVMs,
  # slow to start and big (some 500 MB), so they get fewer.
  # @api private
  PROCESSES = EngineDefaults.for(RUBY_ENGINE).processes

  # The CPUs for each lane of workers, by default (see CLI#parse): half
  # the CPUs make lanes, so that each lane's pair of workers has a CPU of
  # its own. JRuby's and TruffleRuby's JIT compilers keep other CPUs busy,
  # and each of their workers is a big JVM, so they get a lane for every
  # four: more lanes are no faster there, and take more memory.
  # @api private
  CPUS_PER_LANE = EngineDefaults.for(RUBY_ENGINE).cpus_per_lane

  # The seconds a worker may take to load, or to answer a request, by
  # default (see Settings#timeout). JRuby's and TruffleRuby's JVMs take a
  # while to start, and with -Xbatch (see Rubies::JRUBY_WORKER), they
  # compile as they load too: 16 at once can take over a minute.
  # @api private
  TIMEOUT = EngineDefaults.for(RUBY_ENGINE).timeout

  # The seconds a run measures for, at most, by default (see
  # Settings#time_limit and Runner#out_of_time?): two hours, as on JRuby,
  # a benchmark can take half a minute to warm up.
  # @api private
  TIME_LIMIT = 7200.0

  # How a run is set up (see Duel::CLI for where each comes from).
  # @api private
  # Of +jobs+ and +processes+, +fit+ names those Duel may lower to fit
  # the memory available (see Runner#fit): the defaults, but not what
  # an option set. +by_engine+ names those of +jobs+, +processes+ and
  # +timeout+ that nothing set, so that they're to be the defaults of the
  # Rubies the versions run on (see EngineDefaults). +runtime+ is the
  # Runtime they run on (--runtime), or nil. +confirm_gap+ is Runner::CONFIRM_GAP, but in Duel's
  # own tests, which needn't wait.
  Settings = Struct.new(:base, :base_dir, :candidate_dir, :filter, :jobs, :processes, :limit, :confidence, :warm, :force,
    :config_path, :timeout, :ruby, :pushed, :target, :time_limit, :accepted, :repository, :fit, :confirm_gap, :by_engine, :runtime) do
    # @type self: singleton(Settings)
    def self.defaults = new(filter: //, jobs: 1, processes: PROCESSES, limit: 1.02, confidence: 0.99, warm: nil, force: false,
      timeout: TIMEOUT, time_limit: TIME_LIMIT, fit: [], confirm_gap: Runner::CONFIRM_GAP, by_engine: [])
  end

  # One version as a run has it (see Runner#prepare), +name+d "baseline"
  # or "candidate": its tree (+root+), the Ruby its processes run on
  # (Config#ruby), and what they get in their environment (that Ruby's,
  # and what its Config#prepare(:version) blocks gave it). Its +runtime+
  # is its own, over the run's (Settings#runtime).
  # @api private
  Side = Struct.new(:name, :root, :ruby, :env, :engine, :runtime)

  class Side
    # What each version's workers, their directories and their sockets
    # are named for (see #label): "base" and "head", as long as each
    # other, so that the two versions' workers get arguments and
    # environments of the same length. Where a process's stack starts
    # depends on how long they are, and at some lengths, the same code
    # runs the same instructions in more cycles: a version whose workers'
    # were a byte longer could measure slower in every one.
    LABELS = {"baseline" => "base", "candidate" => "head"}.freeze

    # What its workers, and its version's resources, are named for: "base"
    # or "head".
    def label = LABELS.fetch(name)

    # +given+, its environment (#env, or a worker's, with what its prepare
    # blocks set too), with its runtime's options, if it has one (see
    # Runtime#with_options): what its workers start with.
    def with_options(given = env) = runtime ? runtime.with_options(given, engine) : given
  end

  # Measures every benchmark, confirms what looks worse, and reports. A
  # kind of run (see Config#mode) subclasses it, as duel-rank's `duel
  # rank` does: made with .new, run with #run, and judged with #passed?,
  # it overrides what it does its own way: #mode, #sides, #judging and
  # #measuring, what it says as it starts (#announce), what it does with
  # the results once it has confirmed what looked worse (#conclude), its
  # report (#report, #line and #explanation), and its words (#kind,
  # #suspected and #more_times). It builds them on #config, #settings,
  # #out, #benchmarks, #records, #width, #interval_over, #amount,
  # #cut_short, #cut_short_note and Runner.count. The rest is @api
  # private.
  class Runner
    # Measurements again, from scratch, of each benchmark that looked
    # worse, before it fails, and of each that looked faster, before it
    # improved.
    CONFIRM = 3

    # The fewest seconds from the end of one measurement of a suspect to
    # the start of the next (see #confirm). A machine can slow one
    # version's workers for a while, fresh ones too: on a GitHub-hosted
    # runner, identical code measured 4% slower in four measurements in a
    # row, 20 seconds in all, and the same in the next, right after.
    # Measured again at once, a suspect is measured in the same spell,
    # which confirms it. A real slowdown is still there after the wait.
    CONFIRM_GAP = 60.0

    # +number+ of +noun+, in its plural for any number but one ("1
    # benchmark", "2 benchmarks").
    def self.count(number, noun, plural = "#{noun}s") = "#{number} #{(number == 1) ? noun : plural}"

    # A count, an iteration's (a Float, often): to four figures, or one of
    # NUMBER or more (where four figures would be 1e+04) as a whole number
    # (25736 bytes, not 2.574e+04).
    def self.number(value) = (value.abs >= NUMBER) ? value.round.to_s : format("%.4g", value)

    # The least count #number shows as a whole number.
    NUMBER = 9_999.5

    # Bytes of memory, in megabytes to a tenth ("41.5MB").
    def self.mb(bytes) = format("%.1fMB", bytes / 1_048_576.0)

    # Across the board (see Across): {metric => verdict}, "confirmed" in
    # those slower in a second measurement too. Set by #run.
    attr_reader :across

    # The Ruby each version ran on (RUBY_DESCRIPTION), by version, and the
    # seconds the run took. Set by #run.
    attr_reader :rubies, :seconds

    # What the run left undone when it reached its time limit
    # (Settings#time_limit): {"unmeasured" => the benchmarks it didn't
    # measure, "unconfirmed" => those it judged without every
    # measurement again (see #confirm), "across" => whether it judged
    # across the board without measuring every benchmark again (see
    # #judge_across), "unimproved" => those that looked faster it didn't
    # measure again as often as it takes to say they improved (see
    # #improve)}, or nil where it reached none. Set by #run.
    def cut_short
      return if @unmeasured.empty? && @unconfirmed.empty? && !@across_cut && @unimproved.empty?

      {"unmeasured" => @unmeasured, "unconfirmed" => @unconfirmed, "across" => @across_cut, "unimproved" => @unimproved}
    end

    # The configuration, the run's settings (see Settings) and where it
    # prints.
    attr_reader :config, :settings, :out

    # What the workers said of each benchmark (see Definition#to_h), by
    # name, and what their DSL methods recorded (see Duel.record), by key.
    # Set by #run, as it starts measuring.
    attr_reader :benchmarks, :records

    # The names of the benchmarks that only one version's workers defined,
    # by the version that did ("baseline" or "candidate"): both load the
    # same files, so a file has asked which Ruby (or version) it's on. Set
    # by #run, as it starts measuring.
    attr_reader :only_on

    # The files of benchmarks that each version went on without (see
    # Lane#broken), by version.
    # @api private
    attr_reader :broken

    def initialize(config, settings, base_root, out: $stdout)
      @config = config
      @settings = settings
      @base_root = base_root
      @out = out
      @prepared = []
      @started = monotonic
      @lock = Mutex.new
      @unmeasured = [] #: Array[String]
      @unconfirmed = [] #: Array[String]
      @ended = {} #: Hash[String, Float]
      @across_cut = false
      @unimproved = [] #: Array[String]
      @across = {}
    end

    # Returns the Results.
    def run
      CycleClock.prepare
      @started = monotonic
      @dir = Lane.tmpdir
      begin
        compare_all
      ensure
        @prepared.reverse_each(&:stop)
        FileUtils.rm_rf(@dir)
        Resource.evict(@config.cache)
      end
    end

    # Whether nothing got slower: no benchmark, nor all of them together,
    # and none failed.
    def passed?(results) = results.all?(&:passed?) && regressed_across.empty?

    # Whether a benchmark got faster (see Result#improved), which only a
    # run that passed measures again to say.
    def faster?(results) = results.any? { |result| result.improved.any? }

    def regressed_across = @across.select { |_, v| v["confirmed"] }.keys

    # What a run cut short at its time limit left undone (see #cut_short),
    # or nil where it wasn't.
    def cut_short_note
      return unless cut_short

      undone = [("#{Runner.count(@unmeasured.size, kind)} not measured" unless @unmeasured.empty?),
        ("#{Runner.count(@unconfirmed.size, kind)} judged without measuring every one again" unless @unconfirmed.empty?),
        ("across the board judged without measuring again" if @across_cut),
        ("#{Runner.count(@unimproved.size, kind)} that looked faster not measured again as often as it takes to say" unless @unimproved.empty?)].compact
      "the run measured for longer than #{limit_text}: #{undone.join(", ")}. Raise --time-limit, or make the slowest " \
        "#{kind}s quicker to settle"
    end

    # What the run measures, one of them: a benchmark (a rank's is a pair).
    def kind = "benchmark"

    # Whether the run has measured for longer than its time limit
    # (Settings#time_limit). Then it starts nothing more: a benchmark it
    # hasn't measured is an error, unmeasured, and what looked worse is
    # judged on the measurements it has, without measuring it again. It
    # fails what still looks worse in all of them, so a run cut short
    # never passes a regression it would have failed. A measurement still
    # going then stops after the sample it's taking (see Lane#initialize),
    # and is as if it never started.
    def out_of_time?(at = monotonic) = at > deadline

    # When the run reaches its time limit, by the monotonic clock.
    def deadline = @started + @settings.time_limit

    # The plugins the configuration used (Config#plugins), by name.
    def plugins = @config.plugins

    # What a regression's report says of it, line by line: each worse
    # measure an iteration, what its metric said, and where the extra CPU
    # went (see Profile).
    def explained(result) = explanation(result) + profile_lines(result.profile)

    private

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # What #run does, with its versions prepared in its directory: it
    # measures the benchmarks that --filter matches, after it says what
    # it measures (#announce), confirms what looked worse (see #confirm),
    # judges the rest (#conclude), and reports (#report).
    def compare_all
      @sides = prepare
      fit
      names, results = with_lanes do |lanes|
        first = lanes.first #: Lane
        @benchmarks = first.benchmarks
        @records = first.records
        @only_on = first.only_on
        @broken = first.broken
        @rubies = first.rubies
        found = fit_names(measurable.grep(@settings.filter))
        announce(found)
        [found, measure_all(lanes, found)]
      end
      confirm(results.select { |r| r.worse.any? })
      conclude(results, names)
      report(results, @seconds = monotonic - @started)
      results
    end

    # The names of the benchmarks the run measures, of those that --filter
    # matches: `duel`'s are the candidate's, and one that only it defines
    # is skipped, as new.
    def measurable = @benchmarks.keys

    # Says what the run measures, the benchmarks +names+d, as it starts.
    def announce(names)
      @out.puts "Comparing #{Runner.count(names.size, "benchmark")}, #{@settings.jobs} at a time: baseline #{@base_root} " \
        "against candidate #{File.expand_path(@settings.candidate_dir || @config.root)} (slower: a " \
        "#{(@settings.confidence * 100).round(1)}% interval above #{@settings.limit}, #{interval_over})"
      rubies = @rubies #: Hash[String, String]
      rubies.each { |side, ruby| @out.puts "  #{side} on #{ruby}" } if rubies.values.uniq.size > 1
      @settings.runtime&.then { |runtime| @out.puts "  on the runtime #{runtime.name}: #{rubies.fetch("candidate")}" }
      @out.puts "  with plugins #{plugins.join(", ")}" unless plugins.empty?
    end

    # What the run does with +results+, those of the benchmarks +names+d,
    # once it has confirmed what looked worse, before it reports: `duel`
    # judges them across the board (see #judge_across), profiles what
    # regressed, and, where it passed, measures again what looked faster
    # (see #improve).
    def conclude(results, names)
      @across = judge_across(results, names)
      profile(results.select { |r| (r.regressed & r.timed.keys).any? && !@benchmarks.fetch(r.name).fetch("process") })
      # (Last, and only for a run that passes: what failed is reported
      # without waiting for what got faster.)
      improve(results.select(&:better?)) if passed?(results)
    end

    # What a benchmark's interval is over (see Lane#judge_processes): the
    # workers, or the pairs, where they're too few (and says how many it
    # takes, of the first PROCESSES_CHECKED).
    # mutant:disable -- fewer than 2 of each never take an interval over them, and the last checked is only a bound
    def interval_over
      processes = @settings.processes
      workers = Runner.count(processes, "worker process", "worker processes")
      return "over #{workers} of each version" if Lane.by_process?(processes, @settings.confidence)

      least = (1..PROCESSES_CHECKED).find { |k| Lane.by_process?(k, @settings.confidence) }
      "over pairs: #{workers} of each version are too few for an interval over them" + (least ? ", which takes #{least}" : "")
    end

    # The least width of a line's name (see #width).
    NAME_WIDTH = 48

    # The width of each line's name: NAME_WIDTH, or the longest name the
    # run measures (a rank's pair's, say), so the lines' columns line up.
    def width = @width || NAME_WIDTH

    # Makes #width fit +names+, and returns them.
    def fit_names(names) = names.tap { @width = [NAME_WIDTH, *names.map(&:size)].max }

    # The most workers of each version #interval_over looks at, for how
    # many it takes (more would take long to check, and longer to run).
    PROCESSES_CHECKED = 20

    # Each side (see #sides), prepared once for the run, before any of
    # its workers start: its Ruby found (its runtime's, or its own, or
    # --ruby, or Config#ruby), and, once both are (see #default_by_engine), its
    # Config#prepare(:version) blocks run, each given a
    # Resource (named for the side) whose processes stop when the run
    # ends. Its workers are told the kind of run (#mode) and their side
    # (see Duel.mode and Duel.side).
    def prepare
      given = find_rubies
      default_by_engine(given)
      given.each_value do |side|
        side.env = Resource.prepare(@config.prepares.fetch(:version), File.join(@dir, side.label), side.label, side.root,
          env: side.env, ruby: side.ruby, timeout: @settings.timeout, cache: @config.cache, so_far: true) { |resource| @prepared << resource }
        check_gc(side)
        side.env = side.env.merge(MODE => mode.to_s, SIDE => side.label)
      end
    end

    # Each side (see #sides), its Ruby and engine found, with the
    # environment they need. One that can't be, or whose runtime asks for
    # what its Ruby doesn't have, is an Error.
    def find_rubies
      choice = @settings.ruby || @config.ruby
      given = sides
      raise Error, "a run's sides are #{Side::LABELS.keys.join(" and ")}, not #{given.keys.join(", ")}" unless given.keys.sort == Side::LABELS.keys

      given.each do |name, side|
        raise Error, "the #{name} side is named #{side.name.inspect}" unless side.name == name

        runtime = side.runtime ||= @settings.runtime
        side.ruby = Rubies.find(runtime&.ruby || side.ruby || choice, side.root, side.name)
        side.engine = runtime ? runtime.engine(side.ruby) : Rubies.engine(side.ruby)
        side.env = (runtime ? runtime.environment(side.ruby, side.engine) : Rubies.environment(side.ruby)).merge(side.env.to_h)
        check_gc(side)
      end
    end

    # Sets the settings that nothing else did (Settings#by_engine) to the
    # defaults of the Rubies +sides+ run on, whichever Ruby the runner's
    # is: a JRuby's workers need a JRuby's timeout under a runner on CRuby
    # too.
    def default_by_engine(sides)
      defaults = EngineDefaults.for(*sides.each_value.map(&:engine))
      @settings.by_engine.each { |name| @settings[name] = defaults.public_send(name) }
    end

    # Fails where Config#gc turns the collector off and +side+'s Ruby
    # can't (TruffleRuby), or its JRUBY_OPTS choose another collector
    # (see Rubies.worker_environment): before anything of it starts, and
    # again once its prepares (c.prepare(:version)), which may set
    # JRUBY_OPTS, have, before any worker of it does.
    def check_gc(side)
      if @config.gc == :off && side.engine == "truffleruby"
        raise Error, "c.gc = :off: the #{side.name}'s Ruby (#{side.ruby}) is TruffleRuby, whose collector can't be turned off: " \
          "set c.gc to :between_samples or :anytime for it"
      end

      Rubies.worker_environment(side.with_options, side.engine, gc: @config.gc)
    end

    # What each side of the run measures, by name: "baseline" and
    # "candidate", each a Side of its tree (+root+), and where it gives
    # them, its own Ruby (+ruby+, a choice as Config#ruby takes, over the
    # run's) and more of its environment (+env+). `duel`'s are the
    # baseline's tree and the candidate's. A kind of run that measures
    # something else on each side gives its own, or one tree as both's
    # base_root (see .new), as duel-rank's `duel rank` does.
    def sides
      {"baseline" => Side.new("baseline", File.expand_path(@base_root)),
       "candidate" => Side.new("candidate", File.expand_path(@settings.candidate_dir || @config.root))}
    end

    # The kind of run it is (see Duel.mode), whose files its workers load:
    # `duel`'s (Config#benchmarks).
    def mode = :duel

    # The memory Runner#fit leaves for everything but the workers and
    # their resources: the runner, the system, and other processes.
    RESERVE = 1 << 30

    # How much more than what it took to start a pair of workers takes
    # while it measures (its heap grows, and so do its resources'), by
    # Runner#fit's reckoning.
    HEADROOM = 1.25

    # How many times what a worker took as it started one on a JIT's
    # engine takes once it's warm, by Runner#fit's reckoning, as the JIT
    # compiles: a TruffleRuby worker that started at some 510 MB grew to
    # some 1.5 GB (and HEADROOM covers the rest).
    JIT_GROWTH = {"truffleruby" => 2.5}.freeze

    # Fits the run's workers in the memory available (#fit_memory), and in
    # what the plugins' resources allow at once (#fit_limit).
    def fit
      fit_memory unless @settings.fit.empty?
      fit_limit
    end

    # Lowers Settings#jobs, and then Settings#processes, as far as
    # Settings#fit lets it, where their workers (and each one's
    # resources, a database server, say) wouldn't fit in the memory
    # available: more than that and the machine swaps, or a CI runner
    # stops answering and its job is lost. What one worker of each
    # version takes is found by starting them (a lane of them), and every
    # pair is taken to need that, HEADROOM over (and on a JIT's engine,
    # JIT_GROWTH times that, as its workers grow as they warm up), or what
    # the plugins say each worker's resources take at most
    # (Config#worker_memory), if that's more: a database server takes
    # more as it's used.
    def fit_memory
      available = Memory.available or return
      taken = Lane.open(@config, @settings, @sides, processes: 1) { available - (Memory.available || available) }
      said = 2 * @config.worker_memory
      growth = @sides.each_value.map { |side| JIT_GROWTH.fetch(side.engine, 1.0) }.max
      pair = [(taken * HEADROOM * growth).ceil, said].max
      return unless pair.positive?

      fewer = lower([(available - RESERVE) / pair, 1].max) or return
      takes = if said == pair then "#{gigabytes(said)} GB, with its resources, as its plugins say"
      elsif growth > 1 then "#{gigabytes(taken)} GB, with its resources, as it starts, and some #{growth}x that once warm"
      else "#{gigabytes(taken)} GB, with its resources"
      end
      @out.puts "A worker of each version takes #{takes}, of #{gigabytes(available)} GB available, so to fit: #{fewer}"
    end

    # Lowers Settings#jobs, and then Settings#processes, as far as
    # Settings#fit lets it, where more workers, each version's in every
    # lane, would run at once than the plugins say their resources allow
    # (Config#worker_limit): a postgres takes a System V shared memory
    # segment, say, and macOS allows 32 in all, so a worker whose server
    # can't make one fails as it starts. It fails where the settings given
    # would run more anyway.
    def fit_limit
      limit = @config.worker_limit or return
      fewer = lower([limit / 2, 1].max)
      @out.puts "Its plugins' resources allow #{Runner.count(limit, "worker")} at once, as they say, so to fit: #{fewer}" if fewer
      running = 2 * @settings.jobs * @settings.processes
      return if running <= limit

      raise Error, "#{@settings.jobs} at a time of #{Runner.count(@settings.processes, "worker")} of each version run #{running} workers " \
        "at once, but its plugins' resources allow #{limit}, as they say: run fewer (--processes, DUEL_PROCESSES or c.processes, and --jobs)"
    end

    # Lowers Settings#jobs, and then Settings#processes, as far as
    # Settings#fit lets it, to run +pairs+ workers of each version at once
    # at most. Says what it lowered, or nil where it lowered nothing.
    def lower(pairs)
      processes = @settings.fit.include?(:processes) ? [@settings.processes, pairs].min : @settings.processes
      # (More jobs than the settings' are never taken: only fewer are.)
      jobs = @settings.fit.include?(:jobs) ? [pairs / processes, 1].max : @settings.jobs
      fewer = [("#{Runner.count(jobs, "benchmark")} at a time (not #{@settings.jobs})" if jobs < @settings.jobs),
        ("#{Runner.count(processes, "worker")} of each version (not #{@settings.processes})" if processes < @settings.processes)].compact
      return if fewer.empty?

      @settings.jobs = jobs
      @settings.processes = processes
      fewer.join(", and ")
    end

    # +bytes+ in gigabytes, to a tenth.
    def gigabytes(bytes) = format("%.1f", bytes.fdiv(1 << 30))

    def with_lanes
      # @type var lanes: Array[Lane?]
      lanes = []
      @settings.jobs.times { lanes << open_lane }
      yield lanes
    ensure
      # (A lane whose benchmark failed is gone: see #measure_all.)
      lanes.compact.each(&:stop)
    end

    # The verdicts across the board. Those slower are measured again,
    # every benchmark, in fresh processes, and are confirmed if they're
    # still slower. Where the run reaches its time limit before that
    # measurement ends, they're judged on the one measurement: slower in
    # it, so slower. (Judged on the benchmarks the second reached, they
    # could pass where every benchmark is slower.)
    def judge_across(results, names)
      verdicts = across_of(results).verdicts
      slower = verdicts.select { |_, v| v.fetch("verdict") == "slower" }.keys
      return verdicts if slower.empty?
      return cut_across(verdicts, slower, "not measured again") if out_of_time?

      @out.puts "\nMeasuring every benchmark again, in fresh processes: slower across the board in #{slower.join(", ")}?"
      measured = @unmeasured.size
      again = with_lanes { |lanes| measure_all(lanes, names, again: true) }
      # (Each was measured once: not measured again isn't unmeasured.
      # Every lane's thread has ended.)
      if @unmeasured.size > measured
        @unmeasured.pop(@unmeasured.size - measured)
        return cut_across(verdicts, slower, "not all measured again")
      end

      again = across_of(again).verdicts
      slower.each { |metric| verdicts.fetch(metric)["confirmed"] = again.dig(metric, "verdict") == "slower" }
      verdicts
    end

    # +verdicts+, with those +slower+ across the board confirmed, judged
    # on the one measurement: the run reached its time limit, and the
    # benchmarks were +what+.
    def cut_across(verdicts, slower, what)
      @across_cut = true
      @out.puts "\nSlower across the board in #{slower.join(", ")}, #{what}: the run reached its time limit (#{limit_text})"
      slower.each { |metric| verdicts.fetch(metric)["confirmed"] = true }
      verdicts
    end

    # Across the board, of +results+, judged over workers where the run
    # judged benchmarks over them (see Lane.by_process?).
    # mutant:disable -- whether it's over workers is only how fast: results judged over pairs have no workers' medians to find
    def across_of(results) = Across.new(results, confidence: @settings.confidence, by_process: Lane.by_process?(@settings.processes, @settings.confidence))

    def open_lane = Lane.new(@config, @settings, @sides, deadline:, judging:, measuring:)

    # How its lanes judge a benchmark (see Judging): `duel`'s way. A kind
    # of run that judges in its own way gives its own, as duel-rank's
    # `duel rank` does.
    def judging = Judging::DUEL

    # How its lanes measure a benchmark (see Measuring): `duel`'s way. A
    # kind of run that measures in its own way gives its own.
    def measuring = Measuring::DUEL

    # Measures +names+, each lane taking the next in turn. A benchmark
    # that fails is an error, and its lane's workers may be gone, so the
    # lane's next benchmark gets new ones: where they won't start (one
    # doesn't load within the timeout, say, on a runner busy with the
    # other lanes), that benchmark is an error too, and the next tries
    # again. Every lane's thread ends before what one raised is raised,
    # and is killed where the waiting thread raised (Ctrl-C): one starting
    # workers as the run ended would leave them running. Measuring every
    # benchmark +again+ (see #judge_across), it prints no line for one the
    # time limit stopped.
    def measure_all(lanes, names, again: false)
      queue = Queue.new(names.each_with_index)
      queue.close
      # @type var results: Array[Result]
      results = []
      # (Once a thread fails, the others take no more: the run raises,
      # and what they'd measure would be thrown away.)
      failed = false
      # (Each thread returns what it raised, so that joining it raises
      # nothing of its own, and what does is the main thread's: Ctrl-C,
      # or a cancelled job's SIGTERM, which must stop the run at once.)
      threads = lanes.each_index.map do |i|
        Thread.new do
          while !failed && (name, index = queue.deq)
            if out_of_time?
              results[index] = unmeasured(name)
              next
            end

            measured = attempt(name) { lane(lanes, i).compare(name) }
            result = results[index] = measured || unmeasured(name)
            # (In one write: other threads write too. Measuring +again+,
            # one the time limit stopped isn't an error, so its line would
            # say it was: see #judge_across.)
            @out.print "#{line(result)}\n" if measured || !again
            next unless result.error

            lanes.fetch(i)&.stop
            lanes[i] = nil
          end
        rescue Exception => e # rubocop:disable Lint/RescueException
          failed = true
          e
        end
      end
      errors = begin
        threads.filter_map(&:value)
      ensure
        # (Where the waiting thread raised, the lanes' threads end before
        # #with_lanes stops the lanes: one left running could open a lane
        # after that, and leave its workers running.)
        threads.each(&:kill).each(&:join)
      end
      raise errors.first unless errors.empty?

      results
    end

    # The +i+th of +lanes+, opened where it's gone (see #measure_all). Its
    # thread killed as the lane opens, the lane stops what it started (see
    # Lane#initialize). Killed once it's open, it's in +lanes+ first, for
    # #with_lanes to stop.
    # mutant:disable -- a kill between the lane opening and its going in +lanes+ can't be timed in a test
    def lane(lanes, i)
      Thread.handle_interrupt(Object => :never) do
        lanes.fetch(i) || Thread.handle_interrupt(Object => :immediate) { open_lane }.tap { |opened| lanes[i] = opened }
      end
    end

    # Measures +name+ as the block does (on a lane, started where it must
    # be: a lane that won't start fails as a measurement does), noting
    # when the measurement ended (see #confirm). Nil where the run reached
    # its time limit before the measurement ended (TimeUp).
    def attempt(name)
      yield
    rescue TimeUp
      nil
    rescue Failed, SystemCallError, IOError => e
      errored(name, e)
    ensure
      ended(name)
    end

    # Notes that a measurement of +name+ just ended (see #attempt).
    # mutant:disable -- CRuby's Hash#[]= is atomic anyway, and JRuby's isn't
    def ended(name)
      now = monotonic
      @lock.synchronize { @ended[name] = now }
    end

    def errored(name, error) = Result.new(name).tap { |r| r.error = Message.why(error) }

    # A benchmark the run reached its time limit before it measured: an
    # error, so the run fails. (Each lane's thread adds to the list.)
    # mutant:disable -- CRuby's Array#<< is atomic anyway, and JRuby's isn't
    def unmeasured(name)
      @lock.synchronize { @unmeasured << name }
      Result.new(name).tap { |r| r.error = "not measured: the run reached its time limit (#{limit_text})" }
    end

    def limit_text = "#{@settings.time_limit.round}s, --time-limit"

    # Measures each suspect again, from scratch, in fresh processes, until
    # one measurement clears it or CONFIRM agree (and once more for each
    # too close to call, up to CONFIRM more: see Result#confirm), each
    # measurement at least CONFIRM_GAP seconds after its last (see
    # #confirm_once). The suspects take turns, so one's wait is
    # another's measurement, and the waits count towards the time limit.
    # One that can't be measured again is an error: that neither confirms
    # that it's worse nor clears it, so the run fails, and says why.
    def confirm(suspects)
      return if suspects.empty?

      @out.puts "\nMeasuring #{suspected(suspects.size)} again, in fresh processes, " \
        "each #{@settings.confirm_gap.round}s or more after the last, up to #{CONFIRM} times each " \
        "(#{more_times}):"
      # (Each looked worse in its one measurement so far, so it's confirming.)
      pending = suspects
      pending = pending.select { |result| confirm_once(result) } until pending.empty?
    end

    # Judges +result+ on the measurements it has (see #confirm_once): the
    # run reached its time limit. Returns nil: it's measured no more.
    def unconfirmed(result)
      @unconfirmed << result.name
      @out.puts format("  %-*s judged on %s: the run reached its time limit (%s)", width, result.name,
        Runner.count(result.confirmations.size + 1, "measurement"), limit_text)
    end

    # +count+ suspects (see #confirm), as its report says them.
    def suspected(count) = "#{Runner.count(count, "benchmark")} that looked worse"

    # When a suspect is measured again more than CONFIRM times (see
    # Result#confirming?), as #confirm says it.
    def more_times = "#{CONFIRM + 1} if what's slower differs, and once more for each too close to call"

    # Measures +result+ again, once its last measurement is
    # Settings#confirm_gap (CONFIRM_GAP) seconds behind (see #confirm), or
    # where the run would reach its time limit by then, judges it on what
    # it has, at once. Returns whether it's to be measured again (nil, not
    # false, where it's judged on what it has).
    def confirm_once(result)
      at = [@ended.fetch(result.name) + @settings.confirm_gap, monotonic].max
      return unconfirmed(result) if out_of_time?(at)

      seconds = at - monotonic
      sleep(seconds) if seconds.positive?
      again = measure_again(result.name) or return unconfirmed(result)
      if again.error
        result.error = "looked worse (#{result.regressed.join(", ")}), and couldn't be measured again: #{again.error}"
        @out.puts line(again)
      else
        @out.puts line(again) + (result.confirm(again) ? "  (too close to call: once more)" : "")
      end
      result.confirming?
    end

    # Measures each that looked better again, from scratch, in fresh
    # processes, until one measurement clears it or CONFIRM agree, so the
    # report says it improved only as surely as it says one regressed (see
    # Result#judge_improvement). It's last, and only where nothing failed
    # (see #compare_all), and it measures nothing more once the run
    # reaches its time limit (see #cut_short): what it didn't measure
    # again that often didn't improve. One that can't be measured again
    # didn't either: it never fails the run.
    def improve(candidates)
      unless candidates.empty? || out_of_time?
        @out.puts "\nMeasuring #{Runner.count(candidates.size, "benchmark")} that looked faster again, in fresh processes, up to " \
          "#{CONFIRM} times each:"
      end
      candidates.each do |result|
        while result.improving?
          if out_of_time?
            @unimproved << result.name
            break
          end
          again = measure_again(result.name)
          unless again
            @unimproved << result.name
            break
          end
          @out.puts line(again)
          result.rechecks << again
        end
        result.judge_improvement
      end
    end

    # A measurement of the benchmark +name+d again, from scratch, in fresh
    # processes: an error where it fails, or its workers won't start,
    # whatever raised (the blocks that prepare a worker may raise
    # anything), or nil where the run reached its time limit before it
    # ended (see #attempt).
    def measure_again(name)
      Lane.open(@config, @settings, @sides, deadline:, judging:, measuring:) { |lane| attempt(name) { lane.compare(name) } }
    rescue => e
      errored(name, e)
    end

    # Profiles each version on every benchmark slower in time, and keeps
    # the frames whose share of the CPU grew the most (see Profile).
    def profile(regressed)
      regressed.each do |result|
        # (Past the time limit, it starts no workers only to stop them.)
        if out_of_time?
          result.profile = out_of_time_profile
          next
        end

        # (Measured, so with an n, since it regressed.)
        n = result.n #: Integer
        profiles = Lane.open(@config, @settings, @sides, processes: 1, deadline:) { |lane| lane.profile(result.name, n) }
        result.profile = profiles ? Profile.new(profiles).to_h : {"unavailable" => Profile::UNAVAILABLE}
      rescue TimeUp # (the run reached its time limit while its workers started)
        result.profile = out_of_time_profile
      rescue => e # (whatever a prepare block raises: see #measure_again)
        result.profile = {"unavailable" => "#{e.class}: #{e}"}
      end
    end

    # A profile the run reached its time limit before it took.
    def out_of_time_profile = {"unavailable" => "the run reached its time limit (#{limit_text})"}

    def report(results, seconds)
      regressed = results.reject { |r| r.regressed.empty? }
      errors = results.select(&:error)
      @out.puts
      @across.each do |metric, v|
        low, high = v.fetch("interval")
        next unless low # (too few benchmarks to say)

        @out.puts format("across the board: %s %.3f [%.3f, %.3f] %s (limit %.4f, %d benchmarks)", metric, v.fetch("median"),
          low, high, v.fetch("verdict"), v.fetch("limit"), v.fetch("benchmarks"))
      end
      both = @across_cut ? "slower, not measured again (the run reached its time limit)" : "slower in both measurements"
      regressed_across.each { |metric| @out.puts "REGRESSION across the board: #{metric} #{both}" }
      errors.each { |r| @out.puts "ERROR #{r.name}: #{r.error}" }
      cut_short_note&.then { |note| @out.puts "TIME LIMIT: #{note}" }
      regressed.each do |r|
        @out.puts "REGRESSION #{r.name}: " +
          (r.mixed? ? "slower in every measurement, by one of #{r.regressed.join(", ")}" : "worse #{r.regressed.join(", ")} in every measurement")
        explained(r).each { |line| @out.puts "  #{line}" }
      end
      improved = results.reject { |r| r.improved.empty? }
      improved.each { |r| @out.puts "IMPROVEMENT #{r.name}: faster #{r.improved.join(", ")} in every measurement" }
      # (Each benchmark once: a regression's timing may have been unsettled too.)
      unsettled = (results - regressed).count(&:unsettled?)
      @out.puts format("%s in %.0fs: %d regressed, %d faster, %s, %d with a timing too close to the limit to settle",
        Runner.count(results.size, "benchmark"), seconds, regressed.size, improved.size, Runner.count(errors.size, "error"), unsettled)
    end

    def line(result)
      return format("  %-*s skipped: %s", width, result.name, result.skipped) if result.skipped
      return format("  %-*s error", width, result.name) if result.error

      timed = result.timed.map do |metric, t|
        low, high = t.fetch("interval")
        format("%s %.3f [%.3f, %.3f] %s", metric, t.fetch("median"), low, high, t.fetch("verdict"))
      end
      # (An iteration's, as the explanation's are.)
      counted = result.counted.map do |metric, c|
        base, candidate = Result.per_iteration(c)
        # (No unit its name ends in: "retained_objects 2", not "2 objects".)
        named = c.fetch("plural")&.then { |plural| metric.end_with?(plural.tr(" ", "_")) }
        [format("%s %s%s", metric, Runner.number(base), ("→#{Runner.number(candidate)}" unless base == candidate)),
          (unit(candidate, c) unless named)].compact.join(" ")
      end
      memory = result.memory&.then { |m| ["peak_memory #{Runner.mb(m.fetch("baseline"))}→#{Runner.mb(m.fetch("candidate"))}"] }
      format("%s %-*s %5.1fs n=%-6d %s", result.worse.empty? ? " " : "!", width, result.name, result.seconds, result.n,
        (timed + counted + memory.to_a).join("  "))
    end

    # The unit of +measured+ (a result's measure), for +number+ of it: the
    # singular for one, the plural for any other.
    def unit(number, measured) = (number == 1) ? measured.fetch("unit") : measured.fetch("plural")

    # What each measure that's worse measured, an iteration, on each
    # version, and what its metric said of it (Metric#details).
    def explanation(result)
      # (Measured, so with an n, since it regressed.)
      n = result.n #: Integer
      result.regressed.flat_map do |metric|
        timed = result.timed[metric]
        counted = result.counted[metric]
        measured = if timed
          [format("%s: %s → %s an iteration (%.2fx)", metric, amount(timed.fetch("baseline"), n, timed),
            amount(timed.fetch("candidate"), n, timed), timed.fetch("median"))]
        elsif counted
          ["#{metric}: #{amount(counted.fetch("baseline"), n, counted)} → #{amount(counted.fetch("candidate"), n, counted)} an iteration"]
        else
          # (Peak memory: on its line already.)
          [] #: Array[String]
        end
        said = result.details[metric] || Result::NOTHING_SAID
        # (The candidate's first.)
        measured + said.sort.reverse.map { |side, text| "#{metric} (#{side}): #{text}" }
      end
    end

    # +value+ (a sample's, of +n+ iterations) an iteration, in the unit of
    # +measured+ (a result's timed or counted measure): a time unit as
    # time, in the largest unit it makes at least one of, and any other after
    # the number.
    def amount(value, n, measured)
      each = value.fdiv([n, 1].max)
      ns = Metric::TIME_UNITS[measured.fetch("unit")]
      return [Runner.number(each), unit(each, measured)].compact.join(" ") unless ns

      time = each * ns
      shown, size = Metric::TIME_UNITS.reverse_each.find { |_, unit_ns| time >= unit_ns } || ["ns", 1]
      format("%.4g%s", time / size, shown)
    end

    def profile_lines(profile)
      return [] unless profile
      return ["profile: #{profile.fetch("unavailable")}"] if profile.key?("unavailable")

      # (A Profile's: Steep doesn't narrow on key?.)
      grew = profile.fetch("grew") #: Array[Profile::growth]
      gc = profile.fetch("gc") #: Float
      lines = ["where the extra CPU went (as a share of the baseline's: in each frame itself, and with what it called):",
        *grew.map { |frame, own, total| format("  %+6.1f%% %+6.1f%%  %s", own * 100, total * 100, frame) }]
      lines << format("  %+6.1f%%          in garbage collection, apart from the code", gc * 100) unless gc.zero?
      lines
    end
  end
end
