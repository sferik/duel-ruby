# frozen_string_literal: true

require_relative "../duel"
require_relative "bundled_gems"
require_relative "control"
require_relative "message"
require_relative "process_sample"
require_relative "rubies"
require_relative "spawn"

module Duel
  # A worker process (Duel::Worker) running one version of the code.
  # @api private
  class WorkerProcess
    LIB = File.expand_path("..", __dir__)
    # Seconds between looks at a worker that's loading.
    POLL = 0.01
    # Seconds a worker may take to end, once its connection is closed,
    # before it's killed.
    STOP_WAIT = 10
    # Seconds between calls of #request's block as it waits for a reply:
    # seldom enough to be nothing to what's measured.
    LOOK = 1.0
    # The gems that are Duel's: Duel, and its plugins (duel-redis, say).
    DUEL_GEM = /\Aduel(-|\z)/

    attr_reader :label, :benchmarks, :records, :metrics, :memory, :profiler, :jit

    # The Ruby it runs on (RUBY_DESCRIPTION), the native extensions it
    # loaded (see Worker.extensions), those it loaded twice (see
    # Worker.twice), the candidate's Ruby files it loaded (see
    # Worker.foreign), and the directories gems are installed in (see
    # Worker.gem_dirs), and the files it couldn't load (see
    # Worker.load_files).
    attr_reader :description, :extensions, :twice, :foreign, :gem_dirs, :broken

    # Where a worker on +ruby+ loads Duel from, ahead of anything else
    # (a version's own bundle, which may not have Duel, or an older one):
    # the runner's Duel, and every Duel gem (+specs+) the runner loaded
    # (its plugins), so both versions are measured with the same. On the
    # runner's own Ruby, Duel's dependencies (Fiddle) too: on another,
    # their builds wouldn't load.
    def self.load_path(ruby, specs: Gem.loaded_specs)
      duel = specs.select { |name, _| name.match?(DUEL_GEM) }.values
      none = [] #: Array[Gem::BasicSpecification]
      dependencies = Rubies.runner?(ruby) ? specs["duel"]&.runtime_dependencies.to_a.filter_map { |d| specs[d.name] } : none
      [LIB, *(duel + dependencies).flat_map(&:full_require_paths)].uniq
    end

    # +timeout+: the seconds it may take to load, or to answer a request,
    # before it's taken for hung (and killed). It runs on +ruby+ (whose
    # engine is +engine+), with +env+, and on JRuby, the JVM's options for
    # a worker (see Rubies.worker_environment), not given to the processes
    # it starts for a process benchmark (see #run): their boot is measured
    # as it is. It connects over a Unix socket, unless +unix+ is false
    # (see Control). +gc+ is Config#gc. +gems+ are directories to load
    # from after Duel's own (see Runtime#gems).
    def initialize(label, root, candidate_root, dir, config_path:, env:, timeout:, ruby:, engine:, gc:, gems: [], unix: Control::UNIX)
      @label = label
      @timeout = timeout
      @root = root
      @dir = dir
      @env = env
      @ruby = ruby
      @engine = engine
      @gc = gc
      @gems = gems
      server, control = Control.listen(File.join(dir, "#{label}.sock"), unix: unix)
      # (A nil config_path is left out. And the worker gets no other
      # worker's connection: TruffleRuby's sockets aren't close-on-exec,
      # and one left open in another worker would keep it from ending.)
      worker_env = Rubies.worker_environment(env, engine, gc: gc)
      @child = Spawn::STARTER.started(worker_env, [*Rubies.launch(ruby, engine, worker_env),
        *(WorkerProcess.load_path(ruby) + gems).flat_map { |lib| ["-I", lib] }, "-r", "duel/worker", "-e", "Duel::Worker.main(*ARGV)", root,
        candidate_root, control, *[config_path].compact], close_others: true)
      hello = greeted(server, control)
      @benchmarks = hello.fetch("benchmarks").to_h { |b| [b.fetch("name"), b] }
      @records = hello.fetch("records")
      @metrics = hello.fetch("metrics")
      @memory = hello.fetch("memory")
      @profiler = hello.fetch("profiler")
      @jit = hello.fetch("jit")
      @description = hello.fetch("ruby")
      @extensions = hello.fetch("extensions")
      @twice = hello.fetch("twice")
      @foreign = hello.fetch("foreign")
      @gem_dirs = hello.fetch("gem_dirs")
      @broken = hello.fetch("broken")
      # (The process that says hello: the one started may be a script, or
      # on Windows, JRuby's jruby.exe, which started it.)
      @reader = Native::Memory.reader(hello.fetch("pid"))
    end

    # Sends a request, and returns the reply, or raises Failed with its
    # error. Calls the block, if any, every LOOK seconds until it's there.
    def request(op, name, **args, &looking)
      begin
        # (By name: +args+ come by keyword, as Symbols.)
        Message.write(@socket, {"op" => op, "name" => name, **args.transform_keys(&:to_s)})
      rescue *GONE
        exited
      end
      reply = read(&looking)
      raise Failed, "#{@label}: #{reply.fetch("error")}\n  #{reply.fetch("backtrace").join("\n  ")}" if reply.key?("error")

      reply
    end

    # The resident memory it takes now, in bytes, or nil where that can't
    # be told. (Read by the runner, not asked of the worker, whose Ruby may
    # have no way to tell, and which may be in the middle of a sample.)
    def resident = @reader&.resident

    def sample(name, n, runs: 1, count: false) = request("sample", name, n: n, runs: runs, count: count)

    # A run of a process benchmark (see DSL#duel_process): +process+, a
    # fresh process, started as this worker was (on its Ruby, in its
    # version's tree, with its environment), and measured (see
    # ProcessSample#run).
    def run(process)
      # (Code, or a script, without a command.)
      script = process["script"]
      code = process.fetch("code") #: String
      command = process.fetch("command") || [*(@launch ||= Rubies.launch(@ruby, @engine, @env)), "-r", preload, *(script || ["-e", code])]
      runs = @runs ||= ProcessSample.new(@label, env: @env, chdir: @root, log: File.join(@dir, "#{@label}.log"), timeout: @timeout)
      runs.run(command, reported: process.fetch("reported"))
    end

    # Closing the connection ends the worker. One still running +wait+
    # seconds later is killed.
    def stop(wait: STOP_WAIT)
      @runs&.stop
      @socket.close
      @child.stop(wait)
    end

    # Kills it, whatever it's doing.
    def kill = @child.kill

    private

    # The file a process benchmark's Ruby loads first, which puts its
    # version's lib/ on the load path once Bundler has set up the bundle.
    # With -I, it would be there as Bundler evaluates the candidate's
    # gemspec, and one that requires its version from the load path would
    # get the baseline's, not the lockfile's, which a frozen bundle
    # refuses. (Bundler is loaded here because some Rubies load the
    # command line's -r before RUBYOPT's.)
    def preload
      @preload ||= File.join(@dir, "#{@label}.rb").tap do |path|
        # (This worker's copies of its version's native extensions first,
        # where it has them: see Lane.copy_native.)
        libs = [@env[Config::NATIVE_COPIES], File.join(@root, "lib"), *@gems].compact
        File.write(path, <<~RUBY)
          require ENV["BUNDLER_SETUP"] if ENV["BUNDLER_SETUP"]
          $LOAD_PATH.unshift(#{libs.map(&:dump).join(", ")})
        RUBY
      end
    end

    # What the worker says first (see Worker#hello), once it has loaded
    # and connected to +server+ (see #accept). One that doesn't get that
    # far is killed, whatever stopped it (its thread killed as the run
    # ended, say, which raises nothing): left loading, it would go on, and
    # fail to connect to a socket that's gone. Its connection, where it
    # made one, is closed: no lane has it to close (see Lane#stop).
    def greeted(server, address)
      @socket = accept(server, address)
      read.tap { @greeted = true }
    ensure
      unless @greeted
        @child.kill
        @socket&.close
      end
    end

    # The worker's connection, once it has loaded (or Failed if it died,
    # or took too long, first), to +server+, at +address+ (see Control).
    def accept(server, address)
      deadline = monotonic + @timeout
      until server.wait_readable(POLL)
        raise Failed, "#{@label} worker exited while loading" unless @child.alive?
        hung("load") if monotonic > deadline
      end
      server.accept
    ensure
      server.close
      Control.remove(address)
    end

    # What writing to a worker that's gone raises, or reading from one.
    GONE = [Errno::EPIPE, Errno::ECONNRESET].freeze

    def read
      deadline = monotonic + @timeout
      left = @timeout
      until @socket.wait_readable([LOOK, left].min)
        left = deadline - monotonic
        hung("answer") unless left.positive?
        yield if block_given?
      end
      Message.read(@socket) or exited
    rescue *GONE
      exited
    end

    # Fails for a worker that's gone, saying why where that can be told.
    def exited = raise(Failed, "#{@label} worker exited#{why_exited}")

    # Why the worker exited, where that's a JRuby worker that never
    # collects (c.gc = :off) out of heap, or else nil (as for one
    # that hasn't ended STOP_WAIT seconds after it closed its connection).
    def why_exited
      return unless @gc == :off && @engine == "jruby"

      ended = @child.waiter.join(STOP_WAIT) or return
      return unless ended.value.exitstatus == Rubies::OUT_OF_HEAP

      ": it ran out of heap, which c.gc = :off never frees: give its JVM more with -J-Xmx in JRUBY_OPTS, or set c.gc to " \
        ":between_samples"
    end

    # Kills a worker that didn't +what+ within the timeout, and fails.
    def hung(what)
      @child.kill
      raise Failed, "#{@label} worker didn't #{what} within #{@timeout}s (killed: a benchmark that hangs?)"
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
