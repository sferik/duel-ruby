# frozen_string_literal: true

require_relative "test_helper"

class MemcachedTest < PluginTest
  cover "Duel::Memcached*"

  # Mutant runs a mutation's tests in this order (rather than at random),
  # stopping at the first that fails: those that start no server first,
  # then those on the process's shared server, and those that start
  # servers of their own last.
  if defined?(Mutant)
    FIRST = %w[test_used_by_name test_its_cpu_time test_a_value test_a_value_that_isnt_one test_what_a_reading_allocates test_ready test_ready_refused
      test_a_reset_closes_its_connection test_its_statistics test_its_errors test_its_statistics_errors
      test_its_statistics_in_pieces].freeze
    LAST = %w[test_the_server_from_the_environment test_a_server_that_doesnt_start test_a_server_of_the_workers_own
      test_a_server_on_a_port test_on_a_port_on_windows test_its_options test_the_connection
      test_a_port_taken_first test_waits_until_it_answers test_another_workers_server_on_its_port].freeze

    def self.runnable_methods
      super.sort_by { |name| [FIRST.index(name) || (FIRST.size + (LAST.index(name)&.succ || 0)), name] }
    end
  end

  # The plugin registers itself as :memcached, and c.use configures Duel
  # for it once: a server for each worker, and its metrics (its CPU time
  # too, when asked for).
  def test_used_by_name
    config = Duel::Config.new(@dir)
    connection = config.use(:memcached)

    assert_same Duel::Memcached, Duel.plugins.fetch(:memcached)
    assert_instance_of Duel::InWorker, connection
    assert_same connection, config.use(:memcached)
    assert_equal [:memcached], config.plugins
    assert_equal [1, 0, 1], [config.prepares.fetch(:worker).size, config.prepares.fetch(:version).size, config.in_workers.size]
    assert_equal [Duel::Memcached::METRICS.keys], config.metrics.map { |metric| metric.measures.keys }
    assert_equal [Duel::Memcached::METRICS.keys, ["memcached_cpu"]], Duel::Config.new(@dir).tap { |c| c.use(:memcached, cpu: true) }
      .metrics.map { |metric| metric.measures.keys }
  end

  # Unix sockets: Windows's builds of memcached have none (see
  # test_a_server_on_a_port).
  def unix_sockets! = (skip "Windows's memcached has no Unix socket" if Duel.windows?)

  def test_a_server_of_the_workers_own
    unix_sockets!
    socket = worker(config(tcp: false)) do |env|
      socket = env.fetch("DUEL_MEMCACHED_SERVERS")

      assert_equal socket, env.fetch("MEMCACHE_SERVERS")
      assert_equal "memcached.sock", File.basename(socket)
      assert File.absolute_path?(socket), "in the worker's directory"
      assert Duel::Memcached::Connection.ready?(socket)
      assert_equal ["1", (32 << 20).to_s], @connection.value.stats.values_at("threads", "limit_maxbytes")
      socket
    end

    refute Duel::Memcached::Connection.ready?(socket), "stopped with the worker"
  end

  # With +tcp+ (Windows's, by default), on a port of its own, of
  # 127.0.0.1's alone, with the same options, and those it's given.
  def test_a_server_on_a_port
    server = worker(config(tcp: true, settings: {"conn-limit" => 77})) do |env|
      server = env.fetch("DUEL_MEMCACHED_SERVERS")
      stats = @connection.value.stats

      assert_match(/\A127\.0\.0\.1:\d+\z/, server)
      assert_equal server, env.fetch("MEMCACHE_SERVERS")
      assert_equal ["1", (32 << 20).to_s, "77"], stats.values_at("threads", "limit_maxbytes", "max_connections")
      settings = settings(server)

      assert_equal [server[/\d+\z/], "127.0.0.1"], settings.values_at("tcpport", "inter")
      server
    end

    refute Duel::Memcached::Connection.ready?(server), "stopped with the worker"
  end

  # A port taken before its server listens on it (as another process may
  # take one, on Windows) is given up for another: the server that
  # couldn't listen, forgotten, and one started on the next.
  def test_a_port_taken_first
    Duel::Testing.taking_ports(0) do |given|
      worker(config(tcp: true)) do |env|
        server = env.fetch("DUEL_MEMCACHED_SERVERS")

        assert_equal [2, "127.0.0.1:#{given.last}"], [given.size, server]
        assert Duel::Memcached::Connection.ready?(server)
      end
    end
  end

  # Runs the block with +port+ the first that Resource#free_port gives,
  # and the rest free: as where another worker's server took it first.
  def given_first(port)
    free_port = Duel::Resource.instance_method(:free_port)
    given = []
    Duel::Resource.define_method(:free_port) { (given << (given.empty? ? port : free_port.bind_call(self))).last }
    yield given
  ensure
    Duel::Resource.define_method(:free_port, free_port)
  end

  # Another worker's server on its port, which answers as its own would,
  # isn't taken for its own.
  def test_another_workers_server_on_its_port
    worker(config(tcp: true)) do |other|
      server = other.fetch("DUEL_MEMCACHED_SERVERS")
      given_first(Integer(server[/\d+\z/])) do |given|
        worker(config(tcp: true)) do |env|
          assert_equal [2, "127.0.0.1:#{given.last}"], [given.size, env.fetch("DUEL_MEMCACHED_SERVERS")]
        end
      end

      assert Duel::Memcached::Connection.ready?(server), "the other's, still there"
    end
  end

  # It waits until the server answers, too.
  def test_waits_until_it_answers
    answers = Duel::Memcached::Connection.method(:ready?)
    asked = 0
    Duel::Memcached::Connection.define_singleton_method(:ready?) { |at| (asked += 1) > 1 && answers.call(at) }

    worker(config(tcp: true)) { assert_operator asked, :>=, 2 }
  ensure
    Duel::Memcached::Connection.define_singleton_method(:ready?, answers)
  end

  # Elsewhere, by default, on a Unix socket.
  def test_on_a_unix_socket_by_default
    unix_sockets!
    server = Duel::Testing.prepare(config) { |env| env.fetch("DUEL_MEMCACHED_SERVERS") }

    assert_equal "memcached.sock", File.basename(server)
  end

  # On Windows, by default.
  def test_on_a_port_on_windows
    windows = Duel.method(:windows?)
    Duel.define_singleton_method(:windows?) { true }
    server = Duel::Testing.prepare(config) { |env| env.fetch("DUEL_MEMCACHED_SERVERS") }

    assert_match(/\A127\.0\.0\.1:\d+\z/, server)
  ensure
    Duel.define_singleton_method(:windows?, windows)
  end

  # A socket by server: a Unix socket's path, or HOST:PORT (a TCP one's,
  # which sends a command at once, to that host and port).
  def test_a_socket_by_server
    path = File.join(@dir, "fake.sock")
    unix = UNIXServer.new(path)
    tcp = TCPServer.new("127.0.0.1", 0)
    port = tcp.addr.fetch(1)
    opened = []
    connect = TCPSocket.method(:new)
    TCPSocket.singleton_class.define_method(:new) { |*args| (opened << args) && connect.call(*args) }
    begin
      sockets = [path, "127.0.0.1:#{port}"].map { |server| Duel::Memcached::Connection.socket(server) }
    ensure
      TCPSocket.singleton_class.remove_method(:new)
    end

    assert_equal [UNIXSocket, TCPSocket], sockets.map(&:class)
    assert_equal [["127.0.0.1", port]], opened
    assert no_delay?(sockets.last), "no delay"
  ensure
    sockets&.each(&:close)
    unix&.close
    tcp&.close
  end

  # HOST:PORT's host and port; a path's, none.
  def test_an_address
    assert_equal ["127.0.0.1", 11_211], Duel::Memcached::Connection.address("127.0.0.1:11211")
    assert_equal ["cache", 1], Duel::Memcached::Connection.address("cache:1")
    ["/tmp/m.sock", "m.sock", "127.0.0.1", "a:b:1", "/a:1", "a:1x", "a:1\n"].each do |server|
      assert_nil Duel::Memcached::Connection.address(server), server
    end
  end

  def test_its_options
    worker(config(settings: {"memory-limit": 8, "disable-cas": true}, env: %w[CACHE_SERVERS])) do |env|
      assert_equal %w[CACHE_SERVERS DUEL_MEMCACHED_SERVERS], env.keys.sort
      assert_equal (8 << 20).to_s, @connection.value.stats.fetch("limit_maxbytes"), "its own memory-limit wins"
      assert_equal "no", settings(env.fetch("DUEL_MEMCACHED_SERVERS")).fetch("cas_enabled"), "a flag"
    end
  end

  def test_a_server_that_doesnt_start
    error = assert_raises(Duel::Failed) { Duel::Testing.prepare(config(server: "false")) { flunk "started" } }

    assert_match(/\Ahead-1's resource: false(\.exe)? exited before it was ready\z/, error.message)
  end

  # No server on the PATH, or at the path given.
  def test_no_server
    error = assert_raises(Duel::Failed) { Duel::Testing.prepare(config(server: "no-such-memcached")) { flunk "started" } }

    assert_equal "head-1's resource: no no-such-memcached on the PATH (give memcached's path as server:, or DUEL_MEMCACHED_SERVER)", error.message
    %W[#{@dir}/memcached C:\\memcached\\memcached].each do |path|
      error = assert_raises(Duel::Failed) { Duel::Testing.prepare(config(server: path)) { flunk "started" } }

      assert_equal "head-1's resource: no #{path} (give memcached's path as server:, or DUEL_MEMCACHED_SERVER)", error.message, "a path's not on the PATH"
    end
  end

  def test_the_server_from_the_environment
    ENV["DUEL_MEMCACHED_SERVER"] = "false"
    error = assert_raises(Duel::Failed) { Duel::Testing.prepare(config) { flunk "started" } }

    assert_match(/\Ahead-1's resource: false(\.exe)? exited before it was ready\z/, error.message)
  ensure
    ENV.delete("DUEL_MEMCACHED_SERVER")
  end

  def test_measures_what_memcached_did
    config = self.config
    measured = shared do |env|
      cache = Duel::Memcached::Connection.socket(env.fetch("MEMCACHE_SERVERS"))
      Duel::Testing.measure(config) do
        cache.write("set k 0 0 1\r\nv\r\n") # 16 bytes
        cache.gets                         # STORED: 8
        cache.write("get k nope\r\n")      # 12, two keys
        3.times { cache.gets }             # VALUE k 0 1, v, END: 13 + 3 + 5
        cache.write("delete nope\r\n")     # 13
        cache.gets                         # NOT_FOUND: 11
      end
    ensure
      cache&.close
    end

    # (No memcached_cpu unless it's asked for.)
    assert_equal({"memcached_operations" => 4, "memcached_misses" => 2, "memcached_bytes" => 16 + 8 + 12 + 21 + 13 + 11}, measured)
    assert_equal [%w[operation operations], %w[miss misses], %w[B B]], config.metrics.first.settings.values.map { |s| s.values_at(:unit, :plural) }
  end

  # What the plugin's own connection does isn't counted in bytes: its
  # readings, whose length varies. A flush is any client's: an operation,
  # and its bytes.
  def test_its_own_traffic_isnt_counted
    config = self.config
    measured = shared do
      client = Duel::Memcached::Connection.new(Duel::Memcached.servers)
      Duel::Testing.measure(config) do |sample|
        sample.untimed { Duel::Memcached.reset } # (not counted)
        5.times { Duel::Memcached.stats(@connection.value) }
        client.flush_all
      end
    ensure
      client&.close
    end

    assert_equal({"memcached_operations" => 1, "memcached_misses" => 0, "memcached_bytes" => "flush_all\r\nOK\r\n".bytesize}, measured)
  end

  def test_its_cpu_time_when_asked_for
    config = self.config(cpu: true)
    measured = shared do
      Duel::Testing.measure(config) { keep_busy(@connection.value) }
    end

    assert_equal({"memcached_cpu" => {kind: :timed, unit: "µs", floor: 300, limit: 1.05, unit_ns: 1000, across: false}},
      config.metrics.last.settings.transform_values { |s| s.slice(:kind, :unit, :floor, :limit, :unit_ns, :across) })
    assert_operator measured.fetch("memcached_cpu"), :>, 0
    assert_equal 0, measured.fetch("memcached_bytes"), "its readings are the plugin's own too"
  end

  # User and system time, in microseconds.
  def test_its_cpu_time
    connection = Struct.new(:stats_reply).new("STAT pid 1\r\nSTAT rusage_user 0.012345\r\nSTAT rusage_system 1.000020\r\nEND\r\n")

    assert_equal 1_012_365, Duel::Memcached.cpu_time(connection)
  end

  # A statistic's value, read from the reply in place: a whole number, or
  # seconds with their decimals (microseconds, without the point).
  def test_a_value
    stats = "STAT a 0\r\nSTAT b 1234567890\r\nSTAT c 1.000020\r\nSTAT ab 7\r\nEND\r\n"

    assert_equal [0, 1_234_567_890, 1_000_020, 7], %w[a b c ab].map { |name| Duel::Memcached.value(stats, name) }
    assert_equal 1_234_567_897, Duel::Memcached.sum(stats, %w[b ab])
    assert_same Duel::Memcached::NEEDLES["a"], Duel::Memcached::NEEDLES["a"], "made once"
    assert_equal "STAT a ", Duel::Memcached::NEEDLES["a"]
  end

  # One that isn't there, or isn't a number, fails.
  def test_a_value_that_isnt_one
    error = assert_raises(KeyError) { Duel::Memcached.value("STAT ab 1\r\nEND\r\n", "a") }

    assert_equal 'key not found: "a"', error.message
    ["", "x", "-1", "1x", ".5", "1.", "1.x", "1 2", "1\n"].each do |value|
      error = assert_raises(ArgumentError, value) { Duel::Memcached.value("STAT a #{value}\r\nSTAT b 1\r\nEND\r\n", "a") }

      assert_equal "memcached: a isn't a number", error.message
    end
  end

  # Reading the statistics for the metrics allocates only the Hash they
  # make (CRuby's count): the reply is read into the connection's own
  # buffer, and each value read in place. (Over a socket of the test's
  # own, each reply written to it first: no server runs meanwhile.)
  def test_what_a_reading_allocates
    skip "CRuby's allocation count" unless RUBY_ENGINE == "ruby"
    reply = File.read(File.expand_path("../duel/fixtures/stats.txt", __dir__)).gsub("\n", "\r\n").freeze
    connected do |memcached, server|
      assert_equal 0, allocations { server.syswrite(reply) && memcached.stats_reply }
      assert_equal 0, allocations { server.syswrite(reply) && Duel::Memcached.cpu_time(memcached) }
      assert_equal 1, allocations { server.syswrite(reply) && Duel::Memcached.stats(memcached) }
      assert_operator allocations { server.syswrite(reply) && memcached.stats }, :<=, 3 * reply.count("\n")
    end
  end

  # The helpers need only the worker's environment: Duel::Memcached.reset
  # opens a connection of its own.
  def test_for_benchmarks
    shared do |env|
      cache = Duel::Memcached::Connection.socket(env.fetch("MEMCACHE_SERVERS"))
      cache.write("set k 0 0 1\r\nv\r\n")
      cache.gets

      assert_equal env.fetch("DUEL_MEMCACHED_SERVERS"), Duel::Memcached.servers
      assert_equal "OK", Duel::Memcached.reset
      cache.write("get k\r\n")

      assert_equal "END\r\n", cache.gets, "flushed"
    ensure
      cache&.close
    end
  end

  def test_a_reset_closes_its_connection
    ENV["DUEL_MEMCACHED_SERVERS"] = File.join(@dir, "fake.sock")
    sent, closed = fake_server("OK\r\n") { Duel::Memcached.reset }

    assert_equal "flush_all\r\n", sent
    assert closed
  ensure
    ENV.delete("DUEL_MEMCACHED_SERVERS")
  end

  # While a benchmark is measured, a flush would be counted (an
  # operation, and its bytes): it fails, and flushes nothing.
  def test_a_reset_measured
    config = self.config
    shared do |env|
      cache = Duel::Memcached::Connection.socket(env.fetch("MEMCACHE_SERVERS"))
      cache.write("set k 0 0 1\r\nv\r\n")
      cache.gets
      error = assert_raises(Duel::Error) { Duel::Testing.measure(config) { Duel::Memcached.reset } }

      assert_equal "Duel::Memcached.reset: in setup or untimed only (it would be counted)", error.message
      cache.write("get k\r\n")

      assert_equal "VALUE k 0 1\r\n", cache.gets, "not flushed"
    ensure
      cache&.close
    end
  end

  def test_the_connection
    memcached = Duel::Testing.prepare(config) do |env|
      memcached = Duel::Memcached::Connection.new(env.fetch("MEMCACHE_SERVERS"))

      assert_equal "OK", memcached.flush_all
      assert_match(/\A\d+\z/, memcached.stats.fetch("pid"))
      assert_equal "flush_all\r\nOK\r\nstats\r\n".bytesize, memcached.own, "its flush, its reply, and its stats command"
      memcached.send(:request, "nope\r\n")
      error = assert_raises(RuntimeError) { memcached.send(:reply) }
      assert_equal "memcached: ERROR", error.message
      memcached
    end

    assert_raises(IOError, Errno::EPIPE, Errno::ECONNRESET) { memcached.stats }
    refute Duel::Memcached::Connection.ready?(File.join(@dir, "nothing.sock"))
  end

  # The plugin's connection (what c.use returns) is opened in workers
  # (Config#in_worker), not by the runner, which loads .duel.rb too, and
  # closed as they end.
  def test_outside_a_worker
    connection = shared_worker(config) { @connection.value }

    assert_raises(IOError) { connection.stats }
    error = assert_raises(Duel::Error) { @connection.value }

    assert_match(/made in each worker only/, error.message)
  end

  # Statistics as memcached sends them: a value can have spaces.
  def test_its_statistics
    stats = nil
    sent, = fake_server("STAT pid 42\r\nSTAT version 1.6.0 (fake)\r\nEND\r\n") do |path|
      memcached = Duel::Memcached::Connection.new(path)
      stats = memcached.stats
    ensure
      memcached&.close
    end

    assert_equal "stats\r\n", sent
    assert_equal({"pid" => "42", "version" => "1.6.0 (fake)"}, stats)
  end

  # A reply read in pieces, as they come (a value can end in END), and
  # one with no statistics.
  def test_its_statistics_in_pieces
    {["STAT a 1\r\nST", "AT b xEND\r\n", "STAT c 3\r", "\nEND\r", "\n"] => {"a" => "1", "b" => "xEND", "c" => "3"},
     ["END\r\n"] => {}}.each do |reply, expected|
      stats = nil
      fake_server(reply) do |path|
        memcached = Duel::Memcached::Connection.new(path)
        stats = memcached.stats
      ensure
        memcached&.close
      end

      assert_equal expected, stats
    end
  end

  # An error for stats, whole or in pieces, fails, as does a server that
  # hangs up in the middle of a reply.
  def test_its_statistics_errors
    {["ERROR\r\n"] => [RuntimeError, "memcached: ERROR"],
     ["SERVER_ERROR out", " of memory\r", "\n"] => [RuntimeError, "memcached: SERVER_ERROR out of memory"],
     ["STAT a 1\r\n"] => [IOError, "memcached closed the connection"],
     ["END"] => [IOError, "memcached closed the connection"]}.each do |reply, (error_class, message)|
      fake_server(reply, hang_up: true) do |path|
        memcached = Duel::Memcached::Connection.new(path)
        error = assert_raises(error_class) { memcached.stats_reply }

        assert_equal [error_class, message], [error.class, error.message]
      ensure
        memcached&.close
      end
    end
  end

  # Errors, and a server that hangs up.
  def test_its_errors
    {"CLIENT_ERROR bad command line format\r\n" => RuntimeError, "SERVER_ERROR out of memory\r\n" => RuntimeError,
     "" => IOError}.each do |reply, error_class|
      fake_server(reply, hang_up: true) do |path|
        memcached = Duel::Memcached::Connection.new(path)
        error = assert_raises(error_class) { memcached.flush_all }

        assert_equal reply.empty? ? "memcached closed the connection" : "memcached: #{reply.chomp}", error.message
      ensure
        memcached&.close
      end
    end
  end

  # Ready only when the server answers with its version; it hangs up
  # either way.
  def test_ready
    {"VERSION 1.6.0\r\n" => true, "ERROR\r\n" => false}.each do |reply, ready|
      answer = nil
      sent, closed = fake_server(reply) { |path| answer = Duel::Memcached::Connection.ready?(path) }

      assert_equal ready, answer, reply
      assert_equal "version\r\n", sent
      assert closed
    end
    fake_server("", hang_up: true) { |path| refute Duel::Memcached::Connection.ready?(path) }
  end

  # Not ready where nothing listens on the socket's file (as on the
  # server's, between its bind and its listen): CRuby's refusal is an
  # Errno::ECONNREFUSED, and JRuby's an IOError.
  def test_ready_refused
    path = File.join(@dir, "refused.sock")
    UNIXServer.new(path).close # (its file left)

    refute Duel::Memcached::Connection.ready?(path)
    socket = Duel::Memcached::Connection.method(:socket)
    Duel::Memcached::Connection.define_singleton_method(:socket) { |_server| raise IOError, "Connection refused" }

    refute Duel::Memcached::Connection.ready?(path), "JRuby's"
  ensure
    Duel::Memcached::Connection.define_singleton_method(:socket, socket) if socket
  end

  # Its metrics are costly to read, so a benchmark with an
  # around_iteration hook reads them only as each sample starts and
  # stops, and what the hook sends the server (deleting what each
  # iteration wrote) is learned in each worker and taken away: only the
  # iterations' operations and bytes are counted.
  def test_an_around_iteration_hook_left_out
    config = self.config(cpu: true)
    measured = Duel::Testing.prepare(config) do |env|
      cache = Duel::Memcached::Connection.socket(env.fetch("MEMCACHE_SERVERS"))
      around = lambda do |iteration|
        iteration.call
        cache.write("delete k\r\n")
        cache.gets
      end
      Duel::Testing.measure(config, n: 20, around_iteration: around) do
        cache.write("set k 0 0 1\r\nv\r\n") # 16 bytes
        cache.gets                         # STORED: 8
      end
    ensure
      cache&.close
    end

    assert_equal [true, true], config.metrics.map(&:costly?)
    assert_equal [20, 0, 20 * (16 + 8)], measured.values_at("memcached_operations", "memcached_misses", "memcached_bytes")
  end

  private

  # Asks the server for its statistics until its CPU time has gone up, for
  # +seconds+ at most. (Windows counts it in ticks of about 15.6 ms, which
  # a few hundred replies may not take.)
  def keep_busy(connection, seconds: 10)
    before = Duel::Memcached.cpu_time(connection)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until Duel::Memcached.cpu_time(connection) > before || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      200.times { connection.stats }
    end
  end

  # The server's settings (stats settings), by name.
  def settings(server)
    socket = Duel::Memcached::Connection.socket(server)
    socket.write("stats settings\r\n")
    lines = []
    lines << socket.gets.chomp until lines.last == "END"
    socket.close
    lines[0...-1].to_h { |line| line.split(" ", 3).drop(1) }
  end

  # Objects the block allocates, counted the second time it runs: what's
  # made only the first time (Ruby's caches for each call, say) isn't.
  def allocations
    2.times.map do
      before = GC.stat(:total_allocated_objects)
      yield
      GC.stat(:total_allocated_objects) - before
    end.last
  end

  # Yields a connection, and the other end of its socket (for the test
  # to write the server's replies to); closes both after.
  def connected
    path = File.join(@dir, "fake.sock")
    listener = UNIXServer.new(path)
    memcached = Duel::Memcached::Connection.new(path)
    server = listener.accept
    yield memcached, server
  ensure
    [memcached, server, listener].each { |socket| socket&.close }
  end

  # A server on a socket in @dir of its own that reads a request and
  # writes +reply+ (an Array: a piece at a time, a little apart), then
  # hangs up (+hang_up+) or waits a second for the client to. Yields the
  # socket's path; returns what it was sent, and whether the client hung
  # up.
  def fake_server(reply, hang_up: false)
    path = File.join(@dir, "fake.sock")
    server = UNIXServer.new(path)
    thread = Thread.new do
      client = server.accept
      sent = client.readpartial(1024)
      Array(reply).each_with_index do |piece, i|
        sleep 0.05 if i.positive?
        client.write(piece)
      end
      [sent, !hang_up && client.wait_readable(1) && client.read_nonblock(1, exception: false).nil?]
    ensure
      client&.close
    end
    yield path
    thread.value
  ensure
    server&.close
    FileUtils.rm_f(path)
  end
end

# (Too slow for mutation testing: the code they run is covered there by
# the faster tests above.)
class MemcachedComparisonTest < PluginTest
  # Whole comparisons: the same code passes; code that stores more keys
  # fails on its operations (and bytes).
  def test_comparisons
    base = project("base", 1)
    same = Duel::Testing.compare(base, project("same", 1))

    assert_predicate same, :passed?, same.output
    assert_equal 1, same["store"].counted.fetch("memcached_operations").then { |c| c.fetch("candidate") / c.fetch("n") }
    more = Duel::Testing.compare(base, project("more", 2))

    assert_equal %w[memcached_operations memcached_bytes], more["store"].regressed & %w[memcached_operations memcached_bytes], more.output
    assert_includes more.output, "memcached_operations: 1 operation → 2 operations an iteration"
    assert_match(/^  memcached_bytes: [\d.]+ B → [\d.]+ B an iteration$/, more.output)
  end
end
