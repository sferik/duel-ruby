# frozen_string_literal: true

require_relative "duel/version"
require_relative "duel/platform"
require_relative "duel/config"
require_relative "duel/config_file"
require_relative "duel/metric"
require_relative "duel/control"

# Performance regression guards: every benchmark runs on two versions of
# a codebase side by side, the baseline and the candidate, and the
# candidate fails if it's slower at any of them. See the README.
module Duel
  # What Duel raises when something is used wrong, or fails: a setting
  # there isn't, a helper called where it would be counted, a resource
  # that didn't start (Failed).
  class Error < StandardError; end

  # What Duel raises when something a run needs fails: a resource that
  # didn't start (Resource#fail!), two that set a variable differently,
  # a worker that died or hung.
  class Failed < Error; end

  # What a lane raises as it's about to take a sample past the run's
  # time limit (see Lane#initialize's +deadline+): the measurement it was
  # taking stops there, unfinished.
  # @api private
  class TimeUp < Error; end

  # The hooks, which run code around a benchmark's samples: in .duel.rb
  # (Config#setup, say), at the top of a file of benchmarks (DSL#setup),
  # or as an option of one benchmark (DSL#duel's setup:). Where several
  # give one, the configuration's run first, then the file's, then the
  # benchmark's (teardown's in reverse, and around_iteration's outermost
  # first):
  #
  # - setup: once in each worker, before the benchmark's samples
  # - teardown: once in each worker, after them
  # - before_sample: before every sample (the warm-up's too), not
  #   measured
  # - around_iteration: around each iteration, given it (an Iteration) to
  #   run: only the iteration is measured
  # - after_iterations: after each sample's iterations (inside each
  #   iteration, with around_iteration), measured with them
  HOOKS = %i[setup teardown before_sample around_iteration after_iterations].freeze

  # No hooks, by name.
  # @api private
  NO_HOOKS = HOOKS.to_h { |hook| [hook, Array.new(0).freeze] }.freeze #: Hash[Symbol, Array[hook]]

  # A benchmark (see DSL#duel), defined in +file+, judged on what
  # +judge+ says (see JUDGED), whose hooks (those of its file, and its
  # own, +hooks+, by name) it gets. Or a benchmark of a whole +process+
  # (see DSL#duel_process), with no +body+. Its +meta+ is what its kind
  # of run knows of it (see DSL#duel's meta:): a rank's pair's (see
  # DSL#duel_rank) is {"rank" => which pair it is}, and its +entry+ is the
  # entry this worker's side runs, which its +body+ is given (with each
  # of its rank's +cases+, where it has them), timed by its +clock+ (see
  # #cpu). What a metric sees of it (Sample#benchmark) is its +name+ and
  # +judge+, and #timed?, #counted? and #peak_memory?. Its +file+,
  # +body+, +hooks+, +process+, +meta+, +entry+, +cases+ and +clock+,
  # and its writers, are @api private.
  Definition = Struct.new(:name, :judge, :file, :body, :hooks, :process, :meta, :entry, :cases, :clock)

  class Definition
    # Whether it's judged on its timings.
    def timed? = judge.include?(:timed)

    # Whether it's judged on its counts.
    def counted? = judge.include?(:counted)

    # Whether it's judged on its peak memory too.
    def peak_memory? = judge.include?(:peak_memory)

    # Whose CPU time it takes: its +clock+'s, where it has one, or else
    # the benchmark thread's, or (judged on its timings alone, as work on
    # threads of its own is) the process's. A rank's pair is judged on
    # its timings alone, but on the clock its rank says (DSL#duel_rank's
    # cpu:): the thread's by default, as a JIT's compiler threads, still
    # at an entry measured before in the same worker, would make that
    # entry's work the next one's.
    # @api private
    def cpu = clock || (counted? ? :thread : :process)

    # What the runner learns of it (with its +meta+, {} where it has
    # none).
    # @api private
    def to_h = {"name" => name, "judge" => judge.map(&:to_s), "process" => process, "meta" => meta.to_h}
  end

  # The iterations of a benchmark judged on its counts alone (see
  # DSL#duel).
  # @api private
  COUNTS_ONLY = 4

  # What a benchmark can be judged on (see DSL#duel), in this order: its
  # timings, its counts, and its peak memory.
  JUDGED = %i[timed counted peak_memory].freeze #: Array[judged]

  # What a benchmark is judged on, unless it says (see DSL#duel): its
  # timings and its counts.
  JUDGE = %i[timed counted].freeze #: Array[judged]

  # What a process benchmark is judged on (see DSL#duel_process): its CPU
  # time, and its peak memory.
  # @api private
  PROCESS_JUDGE = %i[timed peak_memory].freeze #: Array[judged]

  # What a rank's pairs are judged on (see DSL#duel_rank): their timings
  # alone, as two entries' counts are theirs to differ in.
  # @api private
  RANK_JUDGE = %i[timed].freeze #: Array[judged]

  # The variable that tells a worker the kind of run it's of (see
  # Duel.mode).
  # @api private
  MODE = "DUEL_MODE"

  # The variable that tells a worker its side (see Duel.side). (Side::LABELS,
  # as long as each other, as every worker's environment must be.)
  # @api private
  SIDE = "DUEL_SIDE"

  # What a worker's blocks (Config#in_worker) are given: blocks to run
  # when the worker ends, last first.
  class Stops
    # @api private
    def initialize
      @blocks = []
    end

    # Runs the block when the worker ends.
    def at_stop(&block) = @blocks << block

    # Runs them, last first.
    # @api private
    def run = @blocks.reverse_each(&:call)
  end

  # What Config#in_worker returns: what its block returned in the worker
  # (a connection, say, that metrics and benchmarks use).
  class InWorker
    # The worker's. Outside a worker (the runner's process, or a test not
    # in Duel::Testing.in_worker), it fails.
    def value
      made = @made
      raise Error, "made in each worker only (c.in_worker): in tests, inside Duel::Testing.in_worker" unless made

      made.first
    end

    # @api private
    def made(value) = @made = [value]

    # @api private
    def forget = @made = nil
  end

  class << self
    # The configuration: the project's .duel.rb, or the conventions.
    def config = @config ||= Config.new

    # @api private
    attr_writer :config

    # Yields the configuration (see Config), as .duel.rb does.
    def configure = yield(config)

    # Whether a benchmark is being measured right now: in a worker, inside
    # a sample, but not in its +untimed+ blocks (or in setup). What a
    # plugin's helper does then would be counted (a query it runs, say),
    # so a helper meant for setting up can fail instead.
    def measuring? = @measuring == true

    # Fails while a benchmark is being measured (see #measuring?): a
    # plugin's helper meant for setting up, +name+d, calls it first, since
    # what it does then would be counted.
    #
    #   def self.reset
    #     Duel.unmeasured!("Duel::Redis.reset")
    #     ...
    def unmeasured!(name)
      raise Error, "#{name}: in setup or untimed only (it would be counted)" if measuring?
    end

    # Runs the block with #measuring? as +measuring+, and returns what it
    # does.
    # @api private
    def measured(measuring)
      was = @measuring
      begin
        @measuring = measuring
        yield
      ensure
        @measuring = was
      end
    end

    # Loads a config file (.duel.rb) and returns its configuration: a
    # fresh one, rooted at the project's root (see ConfigFile), which is
    # Duel.config from then on (what the file's Duel.configure sets up).
    # For a tool that reads a project's settings, as a plugin's generator
    # does (duel-rails's): ConfigFile.find finds the file.
    def load_config(path) = ConfigFile.new(path).load

    # Where +method+ is defined ("file:line"), or, for one with no file,
    # whose it is (Kernel, say): for an error about it.
    # @api private
    def where(method) = method.source_location&.join(":") || method.owner.to_s

    # Every benchmark defined, by name.
    # @api private
    def benchmarks = @benchmarks ||= {}

    # What a plugin's DSL methods recorded as the worker loaded its
    # files, beside the benchmarks they defined, under the plugin's own
    # +key+: a Hash, made the first time, which the runner learns (see
    # Duel.records). Its keys and values are what a worker can send: a
    # String, a number, true, false, nil, and Arrays and Hashes of them.
    # `duel rank` records each rank (see DSL#duel_rank) under "ranks", by
    # name: {"order" => its entries' names, "left_out" => {an entry's
    # name => why its skip: left it out}}.
    #
    #   Duel.record("checks")[name] = {"skipped" => why}
    def record(key)
      made = {} #: Hash[untyped, untyped]
      records[key] ||= made
    end

    # Everything recorded (see Duel.record), by key.
    # @api private
    def records = @records ||= {}

    # The kind of run this worker is of, which loads its files alone
    # (see Config#files): :duel, `duel`'s (and outside a worker, as in a
    # plugin's tests), :rank, `duel rank`'s, or a plugin's (see
    # Config#mode). A plugin's DSL method checks it with DSL.only_in.
    def mode = ENV.fetch(MODE, "duel").to_sym

    # This worker's side: "head", the candidate's, or "base", the
    # baseline's, or nil outside a worker. A kind of run that measures one
    # tree runs something else on each side: `duel rank` runs the earlier
    # entry of each of a rank's pairs on the head's side, and the later
    # on the base's.
    def side = ENV.fetch(SIDE, nil)

    # Each file's hooks (see DSL#setup, say), by its path, then by name.
    # @api private
    def file_hooks = @file_hooks ||= Hash.new { |all, file| all[file] = HOOKS.to_h { |hook| [hook, []] } }

    # Adds +block+ as the hook +name+ (one of HOOKS) of the file of
    # benchmarks running (see #defining_file), or else of +file+, the one
    # that gave it (not where the block is: a lambda of a plugin's, say).
    # @api private
    def file_hook(name, block, file)
      hook = hook(name, block)
      file_hooks[defining_file || file].fetch(name) << hook
    end

    # +block+, a hook +name+d (one of HOOKS), or a failure if it isn't
    # one: a Proc (a block, or a lambda), and for around_iteration, one
    # that takes the iteration.
    # @api private
    def hook(name, block)
      raise ArgumentError, "#{name}: give a block (or a lambda), not #{block.inspect}" unless block.is_a?(Proc)
      return block unless name == :around_iteration
      return block if block.arity == 1

      raise ArgumentError, "around_iteration: take the iteration, and run it: { |iteration| ... iteration.call ... }"
    end

    # Registers a plugin, +name+d as its file is required (duel/+name+,
    # which Config#use requires): +plugin+, a module whose +configure+
    # Config#use calls, given the configuration and the options it's used
    # with. Returns its name.
    #
    #   module Duel
    #     module Redis
    #       Duel.plugin(:redis, self)
    #
    #       def self.configure(config, server: "redis-server")
    #         config.prepare(:worker) { |w| ... }
    #       end
    #     end
    #   end
    #
    # Where what it starts for each worker (a database server, say) takes
    # more memory than Duel can see as it starts, its module says how much
    # at most, in bytes, as +worker_memory+: Runner#fit counts that much
    # for each worker, at least, as it fits the workers in the memory
    # available. (A version of Duel before it asked ignores it.)
    #
    #   def self.worker_memory = 450 << 20
    #
    # Where what it starts for each worker takes something the machine has
    # only so much of (a System V shared memory segment, for a postgres:
    # macOS allows 32 in all), it says how many workers' it has room for
    # at once, counting each version's, as +worker_limit+, or nil for no
    # limit: Runner#fit runs no more than that, and fails where the
    # settings given would. (A version of Duel before it asked ignores
    # it.)
    #
    #   def self.worker_limit = 24
    #
    # Its own kinds of benchmark, if it has any, are the methods of its
    # module's DSL module, which files of benchmarks get as .duel.rb uses
    # it (see DSL.add):
    #
    #   module Duel
    #     module MyApp
    #       Duel.plugin(:my_app, self)
    #
    #       module DSL
    #         def duel_request(name, path, **options) = duel(name, **options) { ::MyApp.get(path) }
    #       end
    #     end
    #   end
    def plugin(name, plugin)
      plugins[name] = plugin
      name
    end

    # Every plugin registered, by name.
    # @api private
    def plugins = @plugins ||= {} #: Hash[Symbol, Module & _Plugin]

    # Registers a command of `duel`, +name+d as it's typed (`duel NAME`),
    # and returns its name. `duel NAME` requires duel/command/NAME (from
    # the load path, as Config#use requires a plugin), and runs what that
    # registered: +command+.new(argv, env:, out:, err:).run, with the
    # arguments after NAME, the environment, and where to print, which
    # returns the exit status. So a gem adds a command with a file of its
    # own:
    #
    #   # lib/duel/command/hello.rb
    #   module Duel
    #     module Command
    #       class Hello
    #         Duel.command("hello", self)
    #
    #         def initialize(argv, env:, out:, err:) = (@argv, @out = argv, out)
    #
    #         def run = @out.puts("hello, #{@argv.first}") || 0
    #       end
    #     end
    #   end
    #
    # Duel's own `duel rank` is registered so too, and runs as `duel` does
    # (with its options, .duel.rb, the project's lock and its reports), as
    # a subclass of CLI (see Command::Rank). CLI's hooks for that are
    # Duel's own for now, not for a gem. Duel's commands that aren't
    # registered (init, comment, mark-passed, badge, clean and base) are
    # never looked up, so a command can't take one's name.
    def command(name, command)
      commands[name] = command
      name
    end

    # Every command registered (see Duel.command), by name.
    # @api private
    def commands = @commands ||= {} #: Hash[String, _Command]

    # Whether Duel runs on Windows: for a plugin to do what it does
    # differently there (start its server another way, say). For a
    # plugin's default:
    #
    #   def self.configure(config, pg_ctl: Duel.windows?)
    def windows? = Platform::WINDOWS

    # Whether a server that a plugin starts for a worker can listen on a
    # Unix socket (in the worker's directory) that a worker can reach: not
    # on Windows, nor where Ruby has none (see Control.unix_sockets?).
    # Where it can't, the server listens on a port (see Resource#free_port).
    # For a plugin's default:
    #
    #   def self.configure(config, tcp: !Duel.unix_sockets?)
    def unix_sockets? = Control.unix_sockets?(windows: windows?)

    # Whether +program+ (a plugin's server: postgres, mysqld) is a path,
    # with a / or a \ in it (as Windows's have), not a name to look for on
    # the PATH (see .find_program): for a plugin's error that it isn't
    # there.
    def path?(program) = program.match?(%r{[/\\]})

    # A plugin's server program: +program+ if it's a path (see .path?),
    # expanded (~/mysql/bin/mysqld, say), or the one by that name in one
    # of +path+'s directories, the first one's, as it is or ending with
    # +exe+ (on Windows, .exe: mysqld for mysqld.exe). Nil if there's
    # none.
    #
    #   program = Duel.find_program(server) || w.fail!("no #{server}")
    def find_program(program, path = ENV.fetch("PATH", ""), exe: Platform::EXE)
      files = path?(program) ? [File.expand_path(program)] : path.split(File::PATH_SEPARATOR).map { |dir| File.join(dir, program) }
      files.flat_map { |file| [file, "#{file}#{exe}"] }.find { |file| File.file?(file) && File.executable?(file) }
    end

    # The file of benchmarks that called the DSL method running (see
    # DSL.add), if one is: the file that what it defines is filed
    # under, so it gets that file's hooks, not those of the file the
    # method is in.
    # @api private
    attr_reader :defining_file

    # Runs the block with +file+ as #defining_file, unless a DSL method
    # that called this one gave one already (the outermost, a file of
    # benchmarks, is the one), and returns what it does.
    # @api private
    def defining(file)
      outer = @defining_file
      @defining_file = outer || file
      begin
        yield
      ensure
        @defining_file = outer
      end
    end
  end

  # What files of benchmarks call (the worker gives it to its main
  # object).
  module DSL
    # Adds the public methods of +methods+, a plugin's DSL module (see
    # Duel.plugin), to the DSL, as .duel.rb uses the plugin (see
    # Config#use): files of benchmarks call them on their main object,
    # so they can call #duel. Adding a module's again does nothing.
    #
    # A name the DSL has already fails, and so does one that every object
    # has (Kernel's +test+, say), which it would hide. What a method
    # defines (with #duel or #duel_process, or a hook: #setup, say) is
    # filed under the file of benchmarks that called it, not the
    # plugin's, so it gets that file's hooks, as a benchmark defined
    # there with #duel does.
    # @api private
    def self.add(methods) = methods.public_instance_methods(false).each { |name| define(name, methods) }

    # Adds +methods+' method +name+ to the DSL (see .add), unless it's
    # there already.
    # @api private
    def self.define(name, methods)
      return if DEFINED[name].equal?(methods)

      taken = [self, Object].find { |owner| owner.method_defined?(name) || owner.private_method_defined?(name) }
      raise Error, "#{methods}##{name}: the DSL has #{name} already (#{Duel.where((DEFINED[name] || taken).instance_method(name))})" if taken

      DEFINED[name] = methods
      define_method(name) do |*args, **options, &block|
        # @type var options: Hash[Symbol, untyped]
        # @type var block: (^(*untyped, **untyped) -> untyped)?
        # @type self: Object
        # (Where it's called from: the one frame there always is.)
        # @type var from: Thread::Backtrace::Location
        caller_locations(1, 1) => [from]
        # (The plugin's method as it is now, looked up each call.)
        Duel.defining(from.path) { methods.instance_method(name).bind_call(self, *args, **options, &block) }
      end
    end

    # The plugin's DSL module each method DSL.add added is from (for
    # where it's defined).
    # @api private
    DEFINED = {} #: Hash[Symbol, Module]

    # Defines a benchmark. Its block is timed, run as many times as a
    # sample needs. With a parameter, it's run once a sample and given
    # how many iterations to do:
    #
    #   duel "parse: a document" do
    #     once { @input = File.read("doc.json") } # not timed: once, first
    #     MyLib.parse(@input)                      # timed
    #   end
    #
    #   duel "queue: drain the queue" do |n|
    #     queue = untimed { MyQueue.new(Array.new(n)) } # not timed: every sample
    #     queue.drain
    #   end
    #
    # Options: judge: what it's judged on (see JUDGED), one or a list, if
    # not its timings and its counts: :counted alone for work too slow and
    # light to time (waiting, say), run a few iterations at a time,
    # :timed alone for work done by threads of its own, which make its
    # counts vary (and whose CPU time is the process's, not the benchmark
    # thread's), and :peak_memory too to judge its peak memory. And its
    # own hooks (see HOOKS), lambdas
    # run in its context, after its configuration's and its file's: an
    # around_iteration one takes the iteration (an Iteration) and runs
    # it, and only the iteration is measured, so what it does before and
    # after (rolling back what the iteration wrote, say) isn't.
    #
    #   duel "posts: create", around_iteration: ->(iteration) { rolled_back { iteration.call } } do
    #     Post.create!(title: "Hi")
    #   end
    #
    #   duel "redis: PING", judge: :counted do ... end
    #   duel "server: 10 workers", judge: %i[timed peak_memory] do ... end
    #
    # A plugin's DSL method for a kind of run of its own (see
    # Config#mode) defines its benchmarks with +mode+, so that each is in
    # that kind's files, and gives each +meta+, what the kind of run
    # needs to know of it, under the plugin's own key: a Hash of what a
    # worker can send (see Duel.record). The runner learns it, as the
    # benchmark's "meta".
    #
    #   duel(name, mode: :check, meta: {"check" => {"limit" => 1.1}}) { ... }
    def duel(name, judge: JUDGE, mode: :duel, meta: {}, **hooks, &body)
      if mode == :rank
        raise ArgumentError, "duel #{name.inspect}: mode: :rank: a rank's pairs are duel_rank's, which gives each its rank: call duel_rank"
      end

      DSL.only_in(mode, "duel", name)
      raise ArgumentError, "duplicate benchmark #{name.inspect}" if Duel.benchmarks.key?(name)
      raise ArgumentError, "duel #{name.inspect}: meta: #{meta.inspect}: give a Hash" unless meta.instance_of?(Hash)

      Duel.benchmarks[name] = Definition.new(name, DSL.judged(name, judge), Duel.defining_file || body.source_location.first, body,
        DSL.hooks(name, hooks, body), nil, meta)
    end

    # What a benchmark +name+d is judged on, given +judge+ (one of JUDGED,
    # or a list of them: :timed, :counted, or both, and :peak_memory, with
    # :timed, as it's measured at the timings' number of iterations): a
    # list of them, in JUDGED's order.
    # @api private
    def self.judged(name, judge)
      given = Array(judge)
      valid = (given - JUDGED).empty? && given.intersect?(%i[timed counted]) && (given.include?(:timed) || !given.include?(:peak_memory))
      raise ArgumentError, "duel #{name.inspect}: judge: #{judge.inspect}: give :timed, :counted, or both, and :peak_memory with :timed" unless valid

      JUDGED & given
    end

    # A benchmark's own hooks (+hooks+, by name), each one a hook there
    # is (see Duel.hook): an around_iteration one runs around each
    # iteration, so +body+ (the benchmark's block) can't take them, as it
    # does with +batch+ parameters (one, n: a rank's take the entry too).
    # +method+ and +options+ name the DSL method and its other options,
    # for an error.
    # @api private
    def self.hooks(name, hooks, body, batch: 1, method: "duel", options: "judge, mode, meta")
      unknown = hooks.keys - HOOKS
      raise ArgumentError, "#{method} #{name.inspect}: no option #{unknown.join(", ")} (#{options}, #{HOOKS.join(", ")})" unless unknown.empty?

      hooks.each { |hook, block| Duel.hook(hook, block) }
      raise ArgumentError, "#{method} #{name.inspect}: #{around_with_n(batch)}" if hooks.key?(:around_iteration) && body.arity == batch

      hooks
    end

    # What's wrong with a benchmark's block that takes +batch+ parameters,
    # n among them, where around_iteration runs (see DSL.hooks): it can't
    # take n.
    # @api private
    def self.around_with_n(batch) = "around_iteration runs around each iteration: give the benchmark's block " \
      "#{{1 => "no parameter", 2 => "the entry alone", 3 => "the entry and the case's input alone"}.fetch(batch)}"

    # Defines a benchmark of a whole process, booting an app or requiring
    # a library, say: each of its samples is a fresh process for each
    # version, in turn, started in the version's tree with its
    # environment (and on its Ruby: see Config#ruby), and it's judged on
    # the process's CPU time (its children's too) and, where Duel can tell
    # it, its peak memory.
    #
    #   duel_process "boot: the app", "bin/rails", "runner", "1"
    #   duel_process "boot: require the library", code: %(require "my_gem")
    #
    # A +command+ is run as Process.spawn takes it (one String with
    # spaces is a shell command). Code given as +code+ is run by the
    # version's Ruby, with the version's lib/ first on the load path. A
    # process that fails (a status other than 0) is an error. Each sample
    # is the fastest of +runs+ processes: by default, as many as take about
    # a second of CPU time, up to 3.
    #
    # It isn't run in a worker, so what runs there doesn't apply to it:
    # hooks (the configuration's, and its file's), and plugins' metrics.
    # Nor do #duel's options: given one (around_iteration:, say), it
    # fails.
    def duel_process(name, *command, code: nil, runs: nil, **options)
      DSL.only_in(:duel, "duel_process", name)
      raise ArgumentError, "duplicate benchmark #{name.inspect}" if Duel.benchmarks.key?(name)
      if options.key?(:ruby)
        raise ArgumentError, "duel_process #{name.inspect}: give the code to run as code:, not ruby: (the Ruby it runs on is c.ruby's)"
      end
      raise ArgumentError, "duel_process #{name.inspect}: give a command, or code:, not both" if command.empty? == code.nil?
      counted = runs.nil? || (runs.instance_of?(Integer) && runs.positive?)
      raise ArgumentError, "duel_process #{name.inspect}: runs: is a number of processes a sample, 1 or more, not #{runs.inspect}" unless counted
      unless options.empty?
        raise ArgumentError, "duel_process #{name.inspect}: #{options.keys.join(", ")} #{(options.size == 1) ? "is" : "are"} duel's, " \
          "for a benchmark run in a worker: a process benchmark runs no hooks, and is judged on its CPU time and peak memory alone"
      end

      process = {"command" => (command unless command.empty?), "code" => code, "runs" => runs} #: Definition::process
      Duel.benchmarks[name] = Definition.new(name, PROCESS_JUDGE, Duel.defining_file || caller_locations.fetch(0).path, nil, {}, process)
    end

    # Defines a rank: +order+, the entries it claims are fastest first
    # (a backend's name, say), each run by the block, given it. `duel
    # rank` measures each entry against every one after it (a pair, a
    # benchmark of its own: "+name+: a before b"), and fails if a later
    # one is faster than an earlier one, by more than +limit+ (a ratio,
    # CPU time's limit by default: c.measure("cpu", limit:), or the run's
    # --limit) as surely as `duel` fails a regression. A pair within it is
    # in order, whichever is faster: so +limit+ is how close two entries
    # may be and sit in either order. (Being within it isn't transitive,
    # so neighbors alone wouldn't do: each within it of the next, the
    # last could be faster than the first by much more.)
    #
    #   duel_rank "parse: backends", order: MyLib::BACKENDS, skip: ->(backend) { MyLib.missing(backend) } do |backend|
    #     once { @input = File.read("doc.json") } # not timed
    #     MyLib.parse(@input, backend: backend)   # timed
    #   end
    #
    # Ranks go in files of their own (Config#ranks: duel/**/*_rank.rb, by
    # default), which `duel rank` loads, in each of its workers, and
    # nothing else: `duel` never does, so neither a rank's cost to load nor
    # a benchmark's that this Ruby can't load gets in the other's way. A
    # rank anywhere else fails, as a benchmark in a rank's file does.
    #
    # +skip+, a lambda (or anything that responds to #call), leaves out
    # what this Ruby can't run: given each entry, it returns why it can't
    # (a String), or nil. `duel rank` says what was left out, and why,
    # once, and so does its report. Each entry is named by its #to_s, and
    # each name must be its own.
    #
    # Pairs are judged on their timings alone (CPU time), never their
    # counts: +cpu+ says whose, the benchmark thread's (:thread, the
    # default) or the whole process's (:process). The thread's leaves out
    # what an entry does on other threads, a JVM's garbage collection
    # among it, and neither counts time it spends waiting. With a second
    # parameter, the block is run once a sample, given the entry and how
    # many iterations to do (see #duel).
    #
    # +cases+, a Hash of inputs by name (or a list of them), makes each
    # sample run every case, the block given the entry and the case's
    # input (and then the iterations, with a third parameter), and judges
    # an entry by the geometric mean of its cases' CPU times: each case
    # counts as much as another, however long it takes, as a benchmark
    # script's mean over its inputs does. The hooks are #duel's, and run
    # for each entry.
    def duel_rank(name, order:, skip: nil, cases: nil, limit: nil, cpu: :thread, **hooks, &body)
      DSL.only_in(:rank, "duel_rank", name)
      DSL.check_rank(name, order, skip, cases, limit, cpu, body)
      DSL.hooks(name, hooks, body, batch: cases ? 3 : 2, method: "duel_rank", options: "order, skip, cases, limit, cpu")
      raise ArgumentError, "duplicate rank #{name.inspect}" if Duel.record("ranks").key?(name)

      file = Duel.defining_file || body.source_location.first
      left_out = {} #: Hash[String, String]
      kept = order.reject do |entry|
        why = skip&.call(entry)
        left_out[entry.to_s] = why.to_s if why
      end
      inputs = cases.is_a?(Hash) ? cases.values : cases
      # (A worker of `duel rank` runs the earlier entry on the head's side,
      # the later on the base's: see Duel.side.)
      head = Duel.side == "head"
      pairs = DSL.rank_pairs(name, kept)
      taken = pairs.each_key.find { |pair| Duel.benchmarks.key?(pair) }
      raise ArgumentError, "duplicate benchmark #{taken.inspect}" if taken

      pairs.each do |pair, (earlier, after)|
        rank = {"name" => name, "earlier" => earlier.to_s, "later" => after.to_s, "limit" => limit&.to_f, "cpu" => cpu.to_s,
                "cases" => cases && DSL.case_names(cases)} #: Definition::rank
        Duel.benchmarks[pair] = Definition.new(pair, RANK_JUDGE, file, body, hooks, nil, {"rank" => rank}, head ? earlier : after, inputs, cpu)
      end
      Duel.record("ranks")[name] = {"order" => order.map(&:to_s), "left_out" => left_out}
    end

    # Each pair of a rank +name+d, of the entries it +kept+, by its name
    # ("+name+: a before b"): every earlier entry with every later one.
    # Fails where two pairs would have one name, as entries with
    # " before " in theirs can make.
    # @api private
    def self.rank_pairs(name, kept)
      pairs = {} #: Hash[String, [untyped, untyped]]
      kept.combination(2) do |earlier, after|
        pair = "#{name}: #{earlier} before #{after}"
        if (other = pairs[pair])
          raise ArgumentError, "duel_rank #{name.inspect}: #{other.map(&:to_s)} and #{[earlier, after].map(&:to_s)} " \
            "would both be the pair #{pair.inspect}: give the entries names that don't have \" before \" in them"
        end

        pairs[pair] = [earlier, after]
      end
      pairs
    end

    # The names of a rank's +cases+ (see #duel_rank): a Hash's keys, or a
    # list's places, from 1.
    # @api private
    def self.case_names(cases) = cases.is_a?(Hash) ? cases.keys.map(&:to_s) : (1..cases.size).map(&:to_s)

    # Fails unless this is a worker of +mode+'s, the kind of run (see
    # Duel.mode) whose files a definition of a DSL method +method+, +name+d,
    # goes in, saying which they are, as a plugin's DSL method for its own
    # kind of run checks first:
    #
    #   def duel_check(name, &body)
    #     Duel::DSL.only_in(:check, "duel_check", name)
    #     ...
    def self.only_in(mode, method, name)
      return if Duel.mode == mode

      globs = begin
        " (c.files(#{mode.inspect}): #{Config.list(Duel.config.files(mode)).join(", ")})"
      rescue Error
        # (A kind of run that this run doesn't declare, which has no files:
        # see Config#mode.)
      end
      raise ArgumentError, "#{method} #{name.inspect}: goes in a file of #{DSL.run_of(mode)}#{globs}, " \
        "which #{DSL.run_of(mode)} loads, and #{DSL.run_of(Duel.mode)} doesn't"
    end

    # The command a kind of run is (see Duel.mode), as an error says it.
    # @api private
    def self.run_of(mode) = (mode == :duel) ? "`duel`" : "`duel #{mode}`"

    # Fails unless a rank +name+d has an +order+ (an Array, of entries
    # whose names differ), a +skip+ (nil, or what responds to #call),
    # +cases+ (nil, or a Hash, whose names differ, or an Array, of one
    # case or more), a +limit+
    # (nil, or a finite ratio above 1), a +cpu+ (:thread or :process) and a
    # +body+ that takes the entry (and the case, with cases, and the
    # iterations, at most).
    # @api private
    def self.check_rank(name, order, skip, cases, limit, cpu, body)
      raise ArgumentError, "duel_rank #{name.inspect}: order: is an Array of the entries, fastest first, not #{order.inspect}" unless order.is_a?(Array)

      twice = order.map(&:to_s).tally.select { |_, count| count > 1 }.keys
      raise ArgumentError, "duel_rank #{name.inspect}: order: names #{twice.join(", ")} more than once" unless twice.empty?
      unless skip.nil? || skip.respond_to?(:call)
        raise ArgumentError, "duel_rank #{name.inspect}: skip: is a lambda, given an entry, that says why it's left out, or nil, " \
          "not #{skip.inspect}"
      end
      given = (cases.is_a?(Hash) || cases.is_a?(Array)) && !cases.empty?
      unless cases.nil? || given
        raise ArgumentError, "duel_rank #{name.inspect}: cases: is a Hash of inputs by name, or an Array of them, not #{cases.inspect}"
      end
      # (A list's names, its places, can't repeat.)
      if cases
        twice = case_names(cases).tally.select { |_, count| count > 1 }.keys
        raise ArgumentError, "duel_rank #{name.inspect}: cases: names #{twice.join(", ")} more than once (as a Symbol and a String, say)" unless twice.empty?
      end
      # (A Complex is Numeric, but not above or below anything.)
      ratio = limit.nil? || (limit.is_a?(Numeric) && limit.real? && limit > 1 && limit.finite?)
      raise ArgumentError, "duel_rank #{name.inspect}: limit: is a ratio above 1 (1.05, say), not #{limit.inspect}" unless ratio
      raise ArgumentError, "duel_rank #{name.inspect}: cpu: is :thread or :process, not #{cpu.inspect}" unless %i[thread process].include?(cpu)
      return if body && (cases ? [2, 3] : [1, 2]).include?(body.arity)

      given = cases ? "the entry and the case's input to run: { |entry, input| ... }, or { |entry, input, n| ... }" :
        "the entry to run: { |entry| ... }, or { |entry, n| ... }"
      raise ArgumentError, "duel_rank #{name.inspect}: give the block #{given}"
    end

    # En garde.
    # @api private
    alias_method :⚔️, :duel
    # @api private
    alias_method :⚔, :duel

    # The file's hooks (see HOOKS), for every benchmark in it: run in each
    # benchmark's context, after the configuration's and before the
    # benchmark's own. setup runs once in each worker before a
    # benchmark's samples, and teardown after them (last first).
    # before_sample runs before every sample (the warm-up's too), not
    # measured: to put back what earlier samples changed (data they
    # wrote, say), so that every sample starts alike.
    def setup(&block) = Duel.file_hook(:setup, block, DSL.caller_file)

    def teardown(&block) = Duel.file_hook(:teardown, block, DSL.caller_file)

    def before_sample(&block) = Duel.file_hook(:before_sample, block, DSL.caller_file)

    # Runs the block around each iteration of every benchmark in the
    # file, given the iteration (an Iteration) to run, once: only the
    # iteration is measured.
    def around_iteration(&block) = Duel.file_hook(:around_iteration, block, DSL.caller_file)

    # Runs the block after each sample's iterations of every benchmark in
    # the file (inside each iteration, with around_iteration), measured
    # with them: to do the work they left to be done later.
    def after_iterations(&block) = Duel.file_hook(:after_iterations, block, DSL.caller_file)

    # The file that called the DSL method calling this (the one frame
    # there always is, past it).
    # @api private
    def self.caller_file
      # @type var from: Thread::Backtrace::Location
      caller_locations(2, 1) => [from]
      from.path
    end
  end
end
