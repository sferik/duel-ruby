# frozen_string_literal: true

require_relative "test_helper"

# A worker process as the runner sees it, with what it spawns faked: a
# process that only sleeps (or exits), and the test playing the worker
# over the control socket.
class WorkerProcessTest < DuelTest
  cover "Duel::WorkerProcess*"
  hangs_after 5

  HELLO = {"benchmarks" => [{"name" => "a", "n" => 1}, {"name" => "b", "n" => 2}], "records" => {"ranks" => {"r" => {"order" => %w[x y], "left_out" => {}}}}, "metrics" => [{"name" => "cpu"}],
           "memory" => true, "profiler" => false, "jit" => nil, "ruby" => "ruby 9.9", "extensions" => {"x.so" => "/x.so"}, "twice" => {"y.so" => ["/a/y.so", "/b/y.so"]},
           "foreign" => ["/c/lib/z.rb"], "gem_dirs" => ["/gems/"], "broken" => {"a.rb" => "why"}, "pid" => Process.pid}.freeze

  def setup
    super
    @pids = []
    @waiters = []
    @threads = []
    @workers = []
    @dir = short_tmpdir
  end

  def teardown
    # The fake workers end with their test: one left to fail later, once
    # mutant's Thread.abort_on_exception is back, would end the process.
    # (Their connection closed first: JRuby's Thread#kill doesn't stop a
    # read.)
    @workers.each { |worker| worker.instance_variable_get(:@socket).close }
    @threads.each do |thread|
      thread.kill.join
    rescue # (what it failed with, if it did)
      nil
    end
    @pids.each do |pid|
      Process.kill("KILL", pid)
      Process.wait(pid)
    rescue Errno::ECHILD, Errno::ESRCH, Errno::EPERM
      nil
    end
    super
  end

  # A WorkerProcess whose spawn runs +command+ instead, answering what
  # the block answers each request with (nil: it closes the connection),
  # after +hello+ (nil: nothing, ever). Over a Unix socket, by default,
  # where there are any, or as +unix+ says.
  def worker_process(command = %w[sleep 30], hello: HELLO, config_path: nil, timeout: 5.0, delay: 0, ruby: RbConfig.ruby, engine: "ruby",
    unix: nil, env: {"E" => "1"}, gc: :between_samples, gems: [], &serve)
    @spawned = []
    real = Duel::Spawn::STARTER.method(:started)
    spawned = @spawned
    pids = @pids
    waiters = @waiters
    threads = @threads
    play = method(:play)
    fake = lambda do |env, args, **options|
      spawned << [[env, *args], options]
      control = args.fetch(args.index("/candidate") + 1)
      # (Its socket may be closed under it, when a test is done with it.)
      if hello
        threads << Thread.new do
          Thread.current.report_on_exception = false
          sleep(delay) && play.call(control, hello, &serve)
        end
      end
      real.call({}, command, **options).tap { |child| (pids << child.pid) && (waiters << child.waiter) }
    end
    stub(Duel::Spawn::STARTER, :started, fake) do
      Duel::WorkerProcess.new("head-1", "/base", "/candidate", @dir, config_path: config_path, env: env,
        timeout: timeout, ruby: ruby, engine: engine, gc: gc, **(gems.empty? ? {} : {gems: gems}), **(unix.nil? ? {} : {unix: unix}))
    end.tap { |worker| @workers << worker }
  end

  def play(control, hello, &serve)
    socket = Duel::Control.connect(control)
    Duel::Message.write(socket, hello)
    while (request = Duel::Message.read(socket))
      reply = serve.call(request)
      break socket.close unless reply

      Duel::Message.write(socket, reply)
    end
  end

  def test_starts_a_worker_and_learns_what_it_has
    skip "no Unix sockets here: see test_over_tcp" unless Duel::Control::UNIX

    worker = worker_process

    assert_equal [[{"E" => "1"}, RbConfig.ruby, *Duel::WorkerProcess.load_path(RbConfig.ruby).flat_map { |lib| ["-I", lib] }, "-r",
      "duel/worker", "-e", "Duel::Worker.main(*ARGV)", "/base", "/candidate", File.join(@dir, "head-1.sock")],
      {close_others: true}], @spawned.first
    assert_equal File.expand_path("../lib", __dir__), Duel::WorkerProcess::LIB
    assert_equal "head-1", worker.label
    assert_equal({"a" => {"name" => "a", "n" => 1}, "b" => {"name" => "b", "n" => 2}}, worker.benchmarks)
    assert_equal({"ranks" => {"r" => {"order" => %w[x y], "left_out" => {}}}}, worker.records)
    assert_equal [{"name" => "cpu"}], worker.metrics
    assert_equal [true, false, nil], [worker.memory, worker.profiler, worker.jit]
    assert_equal ["ruby 9.9", {"x.so" => "/x.so"}, {"y.so" => ["/a/y.so", "/b/y.so"]}, ["/c/lib/z.rb"], ["/gems/"], {"a.rb" => "why"}],
      [worker.description, worker.extensions, worker.twice, worker.foreign, worker.gem_dirs, worker.broken]
    refute_path_exists File.join(@dir, "head-1.sock"), "its socket is gone once it's connected"
  end

  # A gem's spec, as Gem.loaded_specs has it.
  Spec = Struct.new(:full_require_paths, :runtime_dependencies)
  Dependency = Struct.new(:name)

  # Duel's lib first, then every Duel gem's (Duel's, its plugins'), and,
  # on the runner's own Ruby, Duel's dependencies'.
  def test_the_load_path
    specs = {"duel" => Spec.new(["/gems/duel/lib"], [Dependency.new("fiddle"), Dependency.new("unloaded")]),
             "duel-redis" => Spec.new(["/gems/duel-redis/lib", "/gems/duel-redis/ext"], []),
             "duelist" => Spec.new(["/gems/duelist/lib"], []), "redis" => Spec.new(["/gems/redis/lib"], []),
             "fiddle" => Spec.new(["/gems/fiddle/lib"], []), "my-duel" => Spec.new(["/gems/my-duel/lib"], [])}
    other = File.join(tmpdir, "ruby").tap { |ruby| File.write(ruby, "") }

    assert_equal [Duel::WorkerProcess::LIB, "/gems/duel/lib", "/gems/duel-redis/lib", "/gems/duel-redis/ext", "/gems/fiddle/lib"],
      Duel::WorkerProcess.load_path(RbConfig.ruby, specs: specs)
    assert_equal [Duel::WorkerProcess::LIB, "/gems/duel/lib", "/gems/duel-redis/lib", "/gems/duel-redis/ext"],
      Duel::WorkerProcess.load_path(other, specs: specs), "not another Ruby's dependencies"
    assert_equal [Duel::WorkerProcess::LIB, "/gems/duel-redis/lib", "/gems/duel-redis/ext"],
      Duel::WorkerProcess.load_path(RbConfig.ruby, specs: specs.except("duel"))
    assert_equal [Duel::WorkerProcess::LIB, "/gems/duel/lib"],
      Duel::WorkerProcess.load_path(RbConfig.ruby, specs: {"duel" => Spec.new([Duel::WorkerProcess::LIB, "/gems/duel/lib"], [])})
    assert_equal [Duel::WorkerProcess::LIB], Duel::WorkerProcess.load_path(RbConfig.ruby, specs: {}), "Duel not as a gem"
    assert_equal Duel::WorkerProcess.load_path(RbConfig.ruby, specs: Gem.loaded_specs), Duel::WorkerProcess.load_path(RbConfig.ruby)
  end

  # A worker on another Ruby, and a process benchmark's runs, started as
  # it was: on its Ruby, in its version's tree, with its environment, by
  # one ProcessSample for its life, stopped with it.
  def test_a_ruby_of_its_own_and_its_processes
    ruby = File.join(tmpdir, "ruby").tap { |path| File.write(path, "") }
    worker = stub(Duel::WorkerProcess, :load_path, ->(given) { ["/lib-for-#{File.basename(given)}"] }) do
      worker_process(%w[sleep 0.2], ruby: ruby, engine: "jruby")
    end

    assert_equal [ruby, "-I", "/lib-for-ruby", "-r"], @spawned.first.first[1, 4]
    assert_equal Duel::Rubies.worker_environment({"E" => "1"}, "jruby", gc: :between_samples), @spawned.first.first.first, "on JRuby, the JVM's options"
    stub(Duel::WorkerProcess, :load_path, ->(_) { [] }) { worker_process(%w[sleep 0.2], ruby: ruby, engine: "jruby", gc: :off) }

    assert_equal Duel::Rubies.worker_environment({"E" => "1"}, "jruby", gc: :off), @spawned.first.first.first, "as c.gc says"
    made = []
    runs = Struct.new(:log) do
      def run(command, reported:) = (log << [command, reported]) && {"timed" => {}}

      def stop = log << :stop
    end.new(made)
    stub(Duel::ProcessSample, :new, ->(*args, **options) { (made << [args, options]) && runs }) do
      assert_equal({"timed" => {}}, worker.run({"command" => %w[bin/rails runner 1], "code" => nil, "reported" => false}))
      worker.run({"command" => nil, "code" => "require 'x'", "reported" => true})
      worker.run({"command" => nil, "code" => nil, "reported" => false, "script" => "/s.rb"})
    end
    worker.stop

    options = {env: {"E" => "1"}, chdir: "/base", log: File.join(@dir, "head-1.log"), timeout: 5.0}

    assert_equal [[["head-1"], options], [%w[bin/rails runner 1], false], [[ruby, "-r", preload, "-e", "require 'x'"], true], [[ruby, "-r", preload, "/s.rb"], false], :stop], made,
      "each run's process, and whether it reports its own CPU time"
    assert_equal preloaded("/base/lib"), File.read(preload)
  end

  # A process benchmark's processes load the worker's copies of its
  # version's native extensions, as the worker does (see
  # Lane.copy_native): their directory first on the load path.
  def test_its_processes_load_its_copies
    env = {Duel::Config::NATIVE_COPIES => "/lane/head-1.native"}
    worker = worker_process(%w[sleep 0.2], env: env)
    made = []
    runs = Struct.new(:log) { def run(command, reported:) = (log << command) && {"timed" => {}} }.new(made)
    stub(Duel::ProcessSample, :new, ->(*) { runs }) { worker.run({"command" => nil, "code" => "1", "reported" => false}) }

    assert_equal [RbConfig.ruby, "-r", preload, "-e", "1"], made.first.last(5)
    assert_equal preloaded("/lane/head-1.native", "/base/lib"), File.read(preload)
  end

  # What a process benchmark's Ruby loads first: Bundler, where there's a
  # bundle, and then +libs+ go on the load path.
  def preload = File.join(@dir, "head-1.rb")

  def preloaded(*libs)
    %(require ENV["BUNDLER_SETUP"] if ENV["BUNDLER_SETUP"]\n$LOAD_PATH.unshift(#{libs.map(&:dump).join(", ")})\n)
  end

  # Of the process that said hello, which may not be the one started.
  def test_its_resident_memory
    read = []
    reader = Struct.new(:resident).new(4096)
    worker = stub(Duel::Native::Memory, :reader, ->(pid) { (read << pid) && reader }) { worker_process(hello: HELLO.merge("pid" => 42)) }

    assert_equal [[42], 4096], [read, worker.resident]
    assert_nil stub(Duel::Native::Memory, :reader, ->(_) {}) { worker_process }.resident, "where it can't be told"
  end

  # Has +worker+ wait for its replies by a clock of its own: each of the
  # first +times+ it waits, nothing has come once its time is up. Returns
  # the seconds it waits, as it does.
  def waiting(worker, times)
    clock = 100.0
    waits = []
    worker.define_singleton_method(:monotonic) { clock }
    worker.instance_variable_get(:@socket).define_singleton_method(:wait_readable) do |seconds|
      next super(10) if waits.size == times

      waits << seconds
      clock += seconds
      nil
    end
    waits
  end

  # The block is called as it waits, every LOOK seconds, not for a reply
  # that's there by then.
  def test_looking_as_it_waits
    worker = worker_process(timeout: 10.0) { {"ok" => true} }
    waits = waiting(worker, 2)
    looks = 0

    assert_equal({"ok" => true}, worker.request("sample", "a") { looks += 1 })
    assert_equal [2, [1.0, 1.0]], [looks, waits]
    worker.request("sample", "a") { looks += 1 }

    assert_equal 2, looks
    waits.clear

    assert_equal({"ok" => true}, worker.request("sample", "a"), "with no block")
    waits.clear

    assert_equal "enough", assert_raises(RuntimeError) { worker.request("sample", "a") { raise "enough" } }.message
  end

  # However often it looks, it waits its timeout, and no longer.
  def test_hung_as_it_looks
    worker = worker_process(timeout: 2.5) { sleep }
    waits = waiting(worker, 9)
    looks = 0
    error = assert_raises(Duel::Failed) { worker.request("sample", "a") { looks += 1 } }

    assert_equal "head-1 worker didn't answer within 2.5s (killed: a benchmark that hangs?)", error.message
    assert_equal [2, [1.0, 1.0, 0.5]], [looks, waits]
  end

  # A timeout shorter than LOOK, too.
  def test_hung_before_it_looks
    worker = worker_process(timeout: 0.2) { sleep }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    with_constants(Duel::WorkerProcess, LOOK: 30.0) { assert_raises(Duel::Failed) { worker.request("sample", "a") } }

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3
  end

  def test_killing_it
    worker = worker_process
    worker.kill

    refute_predicate @waiters.last, :alive?
  end

  # What a runtime has it load besides (see Duel::Runtime#gems) comes
  # after Duel's own, and after the version's in its processes.
  def test_loads_the_gems_its_given
    worker = worker_process(%w[sleep 0.2], gems: %w[/gems/a/lib /gems/b/lib])
    duels = Duel::WorkerProcess.load_path(RbConfig.ruby)
    command = @spawned.first.first

    assert_equal [*(duels + %w[/gems/a/lib /gems/b/lib]).flat_map { |lib| ["-I", lib] }, "-r"], command.drop(2).first((duels.size * 2) + 5)
    made = []
    runs = Struct.new(:log) { def run(command, reported:) = (log << command) && {"timed" => {}} }.new(made)
    stub(Duel::ProcessSample, :new, ->(*) { runs }) { worker.run({"command" => nil, "code" => "1", "reported" => false}) }

    assert_equal [RbConfig.ruby, "-r", preload, "-e", "1"], made.first.last(5)
    assert_equal preloaded("/base/lib", "/gems/a/lib", "/gems/b/lib"), File.read(preload)
  end

  # Where there are no Unix sockets (JRuby on Windows), over a port of
  # 127.0.0.1's, which the worker is told.
  def test_over_tcp
    worker = worker_process(unix: false) { |request| {"got" => request.fetch("name")} }
    control = @spawned.first.first.fetch(-1)

    assert_match Duel::Control::TCP, control
    assert_equal({"got" => "a"}, worker.request("setup", "a"))
    assert_equal "ruby 9.9", worker.description
    assert_empty Dir.children(@dir), "no socket file"
  end

  # Started with what starts its Ruby (see Rubies.launch: on JRuby on
  # Windows, the JVM itself), given the worker's environment, and a
  # process benchmark's runs with what starts it given the version's,
  # asked once.
  def test_what_starts_its_ruby
    jruby = File.join(tmpdir, "jruby").tap { |path| File.write(path, "") }
    asked = []
    launch = ->(ruby, engine, env) { (asked << [ruby, engine, env]) && ["/jvm", "-Dworker=#{env.key?("JRUBY_OPTS")}"] }
    worker = stub(Duel::Rubies, :launch, launch) { worker_process(%w[sleep 0.2], ruby: jruby, engine: "jruby") }

    assert_equal [{"E" => "1"}.merge(Duel::Rubies.worker_environment({"E" => "1"}, "jruby", gc: :between_samples)), "/jvm", "-Dworker=true", "-I"],
      @spawned.first.first.first(4)
    made = []
    runs = Struct.new(:log) { def run(command, reported:) = (log << command) && {"timed" => {}} }.new(made)
    stub(Duel::Rubies, :launch, launch) do
      stub(Duel::ProcessSample, :new, ->(*, **) { runs }) { 2.times { worker.run({"command" => nil, "code" => "1", "reported" => false}) } }
    end

    assert_equal [["/jvm", "-Dworker=false", "-r", preload, "-e", "1"]] * 2, made
    assert_equal [[jruby, "jruby", Duel::Rubies.worker_environment({"E" => "1"}, "jruby", gc: :between_samples)], [jruby, "jruby", {"E" => "1"}]], asked
  end

  def test_a_worker_that_takes_a_while_to_load
    servers = []
    listen = Duel::Control.method(:listen)
    worker = stub(Duel::Control, :listen, ->(path, **options) { listen.call(path, **options).tap { |server, _| servers << server } }) do
      worker_process(hello: HELLO.merge("memory" => false, "profiler" => true, "jit" => "zjit"), delay: 0.1)
    end

    assert_equal [false, true, "zjit"], [worker.memory, worker.profiler, worker.jit]
    assert_predicate servers.first, :closed?
  end

  def test_a_config_file
    worker_process(config_path: "/c/.duel.rb")

    assert_equal "/c/.duel.rb", @spawned.first.first.last
  end

  def test_requests_and_replies
    worker = worker_process { |request| {"got" => request} }

    assert_equal({"got" => {"op" => "setup", "name" => "a", "n" => 2}}, worker.request("setup", "a", n: 2))
    assert_equal({"got" => {"op" => "sample", "name" => "a", "n" => 3, "runs" => 1, "count" => false}}, worker.sample("a", 3))
    assert_equal({"got" => {"op" => "sample", "name" => "a", "n" => 3, "runs" => 2, "count" => true}},
      worker.sample("a", 3, runs: 2, count: true))
  end

  def test_an_error_is_raised
    worker = worker_process { {"error" => "KeyError: no", "backtrace" => ["a.rb:1", "b.rb:2"]} }
    error = assert_raises(Duel::Failed) { worker.request("setup", "x") }

    assert_equal "head-1: KeyError: no\n  a.rb:1\n  b.rb:2", error.message
  end

  def test_a_worker_that_exits
    worker = worker_process { nil }
    error = assert_raises(Duel::Failed) { worker.request("setup", "x") }

    assert_equal "head-1 worker exited", error.message
  end

  # A JRuby worker that never collects (c.gc = :off) and exits as a JVM
  # out of heap does says so, and what to do. Any other exits as it is.
  def test_a_worker_out_of_heap
    exits = ->(status, **options) { worker_process(["sh", "-c", "sleep 0.3; exit #{status}"], **options) { nil } }
    error = assert_raises(Duel::Failed) { exits.call(3, engine: "jruby", gc: :off).request("setup", "x") }

    assert_equal "head-1 worker exited: it ran out of heap, which c.gc = :off never frees: give its JVM more with -J-Xmx in JRUBY_OPTS, " \
      "or set c.gc to :between_samples", error.message
    [[1, {engine: "jruby", gc: :off}], [3, {engine: "jruby"}], [3, {engine: "ruby", gc: :off}]].each do |status, options|
      error = assert_raises(Duel::Failed) { exits.call(status, **options).request("setup", "x") }

      assert_equal "head-1 worker exited", error.message, [status, options].inspect
    end
    gone = exits.call(3, engine: "jruby", gc: :off)
    [[Duel::Message, :write], [Duel::Message, :read]].each do |mod, method|
      [Errno::EPIPE, Errno::ECONNRESET].each do |error_class|
        error = stub(mod, method, ->(*) { raise error_class }) { assert_raises(Duel::Failed) { gone.request("setup", "x") } }

        assert_match(/\Ahead-1 worker exited: it ran out of heap/, error.message, "#{method}: #{error_class}")
      end
    end
    worker = with_constants(Duel::WorkerProcess, STOP_WAIT: 0.1) do
      worker_process(["sh", "-c", "sleep 2; exit 3"], engine: "jruby", gc: :off) { nil }.tap do |w|
        error = assert_raises(Duel::Failed) { w.request("setup", "x") }

        assert_equal "head-1 worker exited", error.message, "not ended yet: can't tell"
      end
    end
    worker.stop(wait: 0)
  end

  def test_a_worker_that_doesnt_answer
    worker = worker_process(timeout: 0.2) { sleep }
    error = assert_raises(Duel::Failed) { worker.request("setup", "x") }

    assert_equal "head-1 worker didn't answer within 0.2s (killed: a benchmark that hangs?)", error.message
    refute_predicate @waiters.first, :alive?, "killed, and waited for"
  end

  def test_a_worker_that_exits_while_loading
    error = assert_raises(Duel::Failed) { worker_process(%w[true], hello: nil) }

    assert_equal "head-1 worker exited while loading", error.message
    assert_empty Dir.children(@dir), "its socket is gone"
  end

  def test_a_worker_that_doesnt_load_in_time
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(Duel::Failed) { worker_process(hello: nil, timeout: 0.2) }

    assert_equal "head-1 worker didn't load within 0.2s (killed: a benchmark that hangs?)", error.message
    # (Far below the worker's 30 s sleep and STOP_WAIT, but a busy runner,
    # Windows's on JRuby, can take seconds to start and kill a process.)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
    refute_predicate @waiters.first, :alive?, "killed, and waited for"
    assert_empty Dir.children(@dir)
  end

  # One whose start is stopped by what raises nothing (its thread killed,
  # as the run ends) is killed: left loading, it would go on.
  def test_a_worker_whose_start_is_stopped
    starting = Thread.new { worker_process(hello: nil) }
    Thread.pass until @waiters.any?
    starting.kill.join

    assert @waiters.first.join(4), "killed, and waited for"
    assert_empty Dir.children(@dir), "its socket is gone"
  end

  # One that connects, then fails before it says hello, is killed, and
  # its connection closed: no lane has it to close.
  def test_a_worker_that_connects_but_doesnt_say_hello
    done = []
    socket = Object.new.tap { |o| o.define_singleton_method(:close) { done << :closed } }
    worker = Duel::WorkerProcess.allocate
    worker.instance_variable_set(:@child, Object.new.tap { |o| o.define_singleton_method(:kill) { done << :killed } })
    worker.define_singleton_method(:accept) { |*| socket }
    worker.define_singleton_method(:read) { raise Duel::Failed, "head-1 worker exited" }

    assert_raises(Duel::Failed) { worker.send(:greeted, nil, nil) }
    assert_equal %i[killed closed], done
  end

  # Stopping, with any kill seen.
  def stop(worker, **options)
    kills = []
    kill = Process.method(:kill)
    stub(Process, :kill, ->(*args) { (kills << args.first) && kill.call(*args) }) { worker.stop(**options) }
    kills
  end

  def test_stop_waits_for_the_worker_to_end
    worker = worker_process(%w[sleep 0.2])
    kills = stop(worker)

    assert_predicate worker.instance_variable_get(:@socket), :closed?
    assert_empty kills
    refute_predicate @waiters.first, :alive?, "waited for"
  end

  def test_stop_kills_a_stuck_worker
    worker = worker_process
    @pids << Process.spawn("true") # (to be waited for after: not by stop)
    sleep 0.1
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    kills = stop(worker, wait: 0.1)

    # (Far below the worker's 30 s sleep: see
    # test_a_worker_that_doesnt_load_in_time.)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
    # (On Windows, its tree killed, with taskkill: see Duel::Spawn.kill_tree.)
    assert_equal (windows? ? [] : ["KILL"]), kills
    refute_predicate @waiters.first, :alive?, "killed, and waited for"
    assert_empty stop(worker), "already gone"
  end

  # One that's gone already, as JRuby on Windows says of a process that
  # ended (EPERM), or as elsewhere (ESRCH), is let be.
  def test_stop_a_worker_said_to_be_gone
    [Errno::EPERM, Errno::ESRCH].each do |error|
      worker = worker_process

      kill = Process.method(:kill)
      gone = ->(pid) { kill.call("KILL", pid) && raise(error) }
      # (On Windows, its tree killed: see Duel::Spawn::Child#kill.)
      stopped = stub(Process, :kill, ->(_, pid) { gone.call(pid) }) do
        stub(Duel::Spawn, :kill_tree, ->(pid, **) { gone.call(pid) }) { worker.stop(wait: 0.1) }
      end

      assert_nil stopped
    end
  end

  def test_waits_ten_seconds_by_default
    assert_equal 10, Duel::WorkerProcess::STOP_WAIT
    worker = worker_process(%w[sleep 0.2])
    waiter = worker.instance_variable_get(:@child).waiter
    joined = []
    stub(waiter, :join, ->(*args) { (joined << args) && waiter.value && waiter }) { worker.stop }

    assert_equal [[10]], joined
  end
end
