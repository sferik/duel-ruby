# frozen_string_literal: true

require_relative "test_helper"
require "timeout"

class RedisTest < PluginTest
  cover "Duel::Redis*"

  # Mutant runs a mutation's tests in this order (rather than at random),
  # stopping at the first that fails: those that start no server first,
  # then those on the process's shared server, and those that start
  # servers of their own last.
  if defined?(Mutant)
    FIRST = %w[test_used_by_name test_a_ping test_a_ping_refused test_a_reset_closes_its_connection test_a_reply_of_another_type test_a_reply_cut_short].freeze
    LAST = %w[test_the_server_from_the_environment test_a_server_that_doesnt_start test_a_server_of_the_workers_own
      test_a_server_on_a_port test_on_a_port_on_windows test_its_options test_its_directory test_the_connection
      test_a_port_taken_first test_waits_until_it_answers test_another_workers_server_on_its_port].freeze

    def self.runnable_methods
      super.sort_by { |name| [FIRST.index(name) || (FIRST.size + (LAST.index(name)&.succ || 0)), name] }
    end
  end

  # The plugin registers itself as :redis, and c.use configures Duel for
  # it once: a server for each worker, and its metrics.
  def test_used_by_name
    config = Duel::Config.new(@dir)
    connection = config.use(:redis)

    assert_same Duel::Redis, Duel.plugins.fetch(:redis)
    assert_instance_of Duel::InWorker, connection
    assert_same connection, config.use(:redis)
    assert_equal [:redis], config.plugins
    assert_equal [1, 0, 1], [config.prepares.fetch(:worker).size, config.prepares.fetch(:version).size, config.in_workers.size]
    assert_equal [%w[redis_cpu redis_commands redis_round_trips]], config.metrics.map { |metric| metric.measures.keys }
    assert_equal [[:timed, 300, false], [:counted, 0, true], [:counted, 0, true]],
      config.metrics.first.settings.values.map { |s| s.values_at(:kind, :floor, :across) }, "redis_cpu judged on each benchmark alone"
  end

  # Unix sockets: there's no Redis for Windows whose Windows's Ruby can
  # reach (see test_a_server_on_a_port).
  def unix_sockets! = (skip "Windows's Redis has Unix sockets of its own, not Windows's" if Duel.windows?)

  def test_a_server_of_the_workers_own
    unix_sockets!
    socket = Duel::Testing.prepare(config(tcp: false)) do |env|
      path = env.fetch("DUEL_REDIS_URL").delete_prefix("unix://")

      assert_equal env.fetch("DUEL_REDIS_URL"), env.fetch("REDIS_URL")
      assert_equal "redis.sock", File.basename(path)
      assert File.absolute_path?(path), "in the worker's directory"
      assert Duel::Redis::Connection.ping(path)
      path
    end

    refute Duel::Redis::Connection.ping(socket), "stopped with the worker"
  end

  # With +tcp+ (Windows's, by default), on a port of its own, of
  # 127.0.0.1's alone, in the worker's directory all the same, and no
  # Unix socket.
  def test_a_server_on_a_port
    url = Duel::Testing.prepare(config(tcp: true, settings: {databases: 4})) do |env|
      url = env.fetch("DUEL_REDIS_URL")
      redis = Duel::Redis::Connection.new(url)
      dir = redis.call("CONFIG", "GET", "dir").last

      assert_equal [["save", ""], ["appendonly", "no"], ["databases", "4"]], %w[save appendonly databases].map { |name| redis.call("CONFIG", "GET", name) },
        "its options, and those it's given"

      assert_match %r{\Aredis://127\.0\.0\.1:\d+\z}, url
      assert_equal url, env.fetch("REDIS_URL")
      assert_equal [["bind", "127.0.0.1"], ["port", url[/\d+\z/]], ["unixsocket", ""]],
        %w[bind port unixsocket].map { |name| redis.call("CONFIG", "GET", name) }
      # (Told by its name, as writing nothing there tells nothing: a
      # mutation that dropped --dir would write in the project.)
      assert_equal "head-1-1", File.basename(dir), "in the worker's directory"
      redis.close
      url
    end

    refute Duel::Redis::Connection.ping(url), "stopped with the worker"
  end

  # A port taken before its server listens on it (as another process may
  # take one, on Windows) is given up for another: the server that
  # couldn't listen, forgotten, and one started on the next.
  def test_a_port_taken_first
    Duel::Testing.taking_ports(0) do |given|
      Duel::Testing.prepare(config(tcp: true)) do |env|
        url = env.fetch("DUEL_REDIS_URL")

        assert_equal [2, "redis://127.0.0.1:#{given.last}"], [given.size, url]
        assert Duel::Redis::Connection.ping(url)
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
    Duel::Testing.prepare(config(tcp: true)) do |other|
      port = Integer(other.fetch("DUEL_REDIS_URL")[/\d+\z/])
      given_first(port) do |given|
        Duel::Testing.prepare(config(tcp: true)) do |env|
          assert_equal [2, "redis://127.0.0.1:#{given.last}"], [given.size, env.fetch("DUEL_REDIS_URL")]
        end
      end

      assert Duel::Redis::Connection.ping(other.fetch("DUEL_REDIS_URL")), "the other's, still there"
    end
  end

  # A server's own pid, as it says: none where there's no server, or
  # where it wants a password.
  def test_whose_server_it_is
    Duel::Testing.prepare(config(tcp: true)) do |env|
      url = env.fetch("DUEL_REDIS_URL")
      pid = Duel::Redis::Connection.pid(url)
      file = File.join(Dir.mktmpdir("duel"), "pid")

      assert_match(/\A\d+\z/, pid)
      refute Duel::Redis.own?(url, file), "no pid file"
      File.write(file, "#{pid}\n")

      assert Duel::Redis.own?(url, file)
      File.write(file, "1#{pid}\n")

      refute Duel::Redis.own?(url, file), "another's"
      Duel::Redis::Connection.new(url).call("CONFIG", "SET", "requirepass", "secret")

      assert_nil Duel::Redis::Connection.pid(url)
      closed = 0
      connection = Object.new
      connection.define_singleton_method(:call) { |*| "process_id:12\r\n" }
      connection.define_singleton_method(:close) { closed += 1 }
      made = Duel::Redis::Connection.method(:new)
      Duel::Redis::Connection.define_singleton_method(:new) { |_| connection }

      assert_equal ["12", 1], [Duel::Redis::Connection.pid(url), closed], "closed after"
    ensure
      Duel::Redis::Connection.define_singleton_method(:new, made) if made
      FileUtils.rm_rf(File.dirname(file))
    end

    assert_nil Duel::Redis::Connection.pid("redis://127.0.0.1:1"), "no server"
  end

  # It waits until the server answers, too.
  def test_waits_until_it_answers
    answers = Duel::Redis::Connection.method(:ping)
    asked = 0
    Duel::Redis::Connection.define_singleton_method(:ping) { |at| (asked += 1) > 1 && answers.call(at) }

    Duel::Testing.prepare(config(tcp: true)) { assert_operator asked, :>=, 2 }
  ensure
    Duel::Redis::Connection.define_singleton_method(:ping, answers)
  end

  # Elsewhere, by default, on a Unix socket.
  def test_on_a_unix_socket_by_default
    unix_sockets!
    url = Duel::Testing.prepare(config) { |env| env.fetch("DUEL_REDIS_URL") }

    assert_match %r{\Aunix://.+/redis\.sock\z}, url
  end

  # On Windows, by default.
  def test_on_a_port_on_windows
    windows = Duel.method(:windows?)
    Duel.define_singleton_method(:windows?) { true }
    url = Duel::Testing.prepare(config) { |env| env.fetch("DUEL_REDIS_URL") }

    assert_match %r{\Aredis://}, url
  ensure
    Duel.define_singleton_method(:windows?, windows)
  end

  def test_its_options
    Duel::Testing.prepare(config(settings: {"databases" => 4, "save" => "60 1"}, env: %w[CACHE_URL])) do |env|
      redis = Duel::Redis::Connection.new(env.fetch("CACHE_URL"))

      assert_equal %w[CACHE_URL DUEL_REDIS_URL], env.keys.sort
      assert_equal ["save", "60 1"], redis.call("CONFIG", "GET", "save"), "over its own"
      assert_raises(RuntimeError) { redis.call("SELECT", 4) }
      redis.call("SELECT", 3)
    end
  end

  # The server works in the worker's directory: what a user's options make
  # it write (an append-only file, here) goes there, not in the project.
  def test_its_directory
    unix_sockets!
    Duel::Testing.prepare(config(tcp: false, settings: {appendonly: "yes"})) do |env|
      dir = File.dirname(env.fetch("REDIS_URL").delete_prefix("unix://"))
      redis = Duel::Redis::Connection.new(env.fetch("REDIS_URL"))

      assert_equal ["dir", File.realpath(dir)], redis.call("CONFIG", "GET", "dir")
      assert_path_exists File.join(dir, "appendonlydir"), "the append-only file's, in the worker's directory"
      refute_path_exists "appendonlydir", "and not in the project"
    end
  end

  # Nothing written to disk: no snapshots, no append-only file.
  def test_no_persistence
    shared do |env|
      socket = Duel::Redis::Connection.socket(env.fetch("REDIS_URL"))
      socket.write("CONFIG GET save\r\nCONFIG GET appendonly\r\n")

      assert_equal ["*2", "$4", "save", "$0", "", "*2", "$10", "appendonly", "$2", "no"], Array.new(10) { socket.gets.chomp }
    ensure
      socket&.close
    end
  end

  def test_the_server_from_the_environment
    ENV["DUEL_REDIS_SERVER"] = "false"
    error = assert_raises(Duel::Failed) { Duel::Testing.prepare(config) { flunk "started" } }

    assert_match(/\Ahead-1's resource: false(\.exe)? exited before it was ready\z/, error.message)
  ensure
    ENV.delete("DUEL_REDIS_SERVER")
  end

  def test_a_server_that_doesnt_start
    error = assert_raises(Duel::Failed) { Duel::Testing.prepare(config(server: "false")) { flunk "started" } }

    assert_match(/\Ahead-1's resource: false(\.exe)? exited before it was ready\z/, error.message)
  end

  # No server on the PATH, or at the path given.
  def test_no_server
    error = assert_raises(Duel::Failed) { Duel::Testing.prepare(config(server: "no-such-redis-server")) { flunk "started" } }

    assert_equal "head-1's resource: no no-such-redis-server on the PATH (give redis-server's path as server:, or DUEL_REDIS_SERVER)", error.message
    %W[#{@dir}/redis-server C:\\redis-server\\redis-server].each do |path|
      error = assert_raises(Duel::Failed) { Duel::Testing.prepare(config(server: path)) { flunk "started" } }

      assert_equal "head-1's resource: no #{path} (give redis-server's path as server:, or DUEL_REDIS_SERVER)", error.message, "a path's not on the PATH"
    end
  end

  def test_measures_what_redis_did
    config = self.config
    measured = shared do |env|
      redis = Duel::Redis::Connection.new(env.fetch("REDIS_URL"))
      Duel::Testing.measure(config) { 3.times { |i| redis.call("SET", "k#{i}", "v") } }
    end

    assert_equal 3, measured.fetch("redis_commands"), "the readings' own INFO taken away"
    assert_equal 3, measured.fetch("redis_round_trips")
    assert_operator measured.fetch("redis_cpu"), :>, 0
    assert_equal [[:timed, "µs", "µs"], [:counted, "command", "commands"], [:counted, "round trip", "round trips"]],
      config.metrics.first.settings.values.map { |s| s.values_at(:kind, :unit, :plural) }
  end

  # The readings themselves: every command and reply so far, and every
  # command's time but INFO's.
  def test_its_statistics
    shared do |env|
      redis = Duel::Redis::Connection.new(env.fetch("REDIS_URL"))
      redis.call("CONFIG", "RESETSTAT")
      first = Duel::Redis.stats(redis)
      second = Duel::Redis.stats(redis)

      assert_equal [1, 1], first.values_at("redis_commands", "redis_round_trips"), "CONFIG RESETSTAT's"
      assert_equal [2, 2], second.values_at("redis_commands", "redis_round_trips"), "and the first INFO's"
      assert_equal first.fetch("redis_cpu"), second.fetch("redis_cpu"), "but not its time"
      1000.times { |i| redis.call("SET", "k#{i}", "v") }

      assert_operator Duel::Redis.stats(redis).fetch("redis_cpu"), :>, 100, "a thousand SETs' microseconds"
    end
  end

  # A flush while a benchmark is measured would be counted (a command,
  # and a round trip): it fails, and flushes nothing.
  def test_a_reset_measured
    config = self.config
    shared do |env|
      redis = Duel::Redis::Connection.new(env.fetch("REDIS_URL"))
      redis.call("SET", "k", "v")
      error = assert_raises(Duel::Error) { Duel::Testing.measure(config) { Duel::Redis.reset } }

      assert_equal "Duel::Redis.reset: in setup or untimed only (it would be counted)", error.message
      assert_equal 1, redis.call("DBSIZE")
      Duel::Testing.measure(config) { |sample| sample.untimed { Duel::Redis.reset } }

      assert_equal 0, redis.call("DBSIZE"), "untimed: flushed"
    end
  end

  # The helpers need only the worker's environment: Duel::Redis.reset
  # opens a connection of its own.
  def test_for_benchmarks
    shared do |env|
      redis = Duel::Redis::Connection.new(env.fetch("REDIS_URL"))
      redis.call("SET", "k", "v")

      assert_equal env.fetch("DUEL_REDIS_URL"), Duel::Redis.url
      assert_equal "OK", Duel::Redis.reset
      assert_equal 0, redis.call("DBSIZE")
    end
  end

  def test_a_reset_closes_its_connection
    ENV["DUEL_REDIS_URL"] = "unix://#{File.join(@dir, "fake.sock")}"
    sent, closed = fake_server("+OK\r\n") { Duel::Redis.reset }

    assert_equal "*1\r\n$8\r\nFLUSHALL\r\n", sent
    assert closed
  ensure
    ENV.delete("DUEL_REDIS_URL")
  end

  # The plugin's connection (what c.use returns) is opened in workers
  # (Config#in_worker), not by the runner, which loads .duel.rb too, and
  # closed as they end.
  def test_outside_a_worker
    connection = nil
    config = Duel::Config.new(@dir).tap { |c| connection = c.use(:redis) }
    redis = shared_worker(config) { connection.value.tap { |r| assert_match(/^redis_version:/, r.call("INFO", "server")) } }

    assert_raises(IOError) { redis.call("PING") }
    error = assert_raises(Duel::Error) { connection.value }

    assert_match(/made in each worker only/, error.message)
  end

  def test_the_connection
    redis = Duel::Testing.prepare(config) do |env|
      redis = Duel::Redis::Connection.new(env.fetch("REDIS_URL"))

      assert_equal "OK", redis.call("SET", "k", "a value")
      assert_equal "a value", redis.call("GET", "k")
      assert_equal 1, redis.call("DEL", "k")
      error = assert_raises(RuntimeError) { redis.call("NOPE") }
      assert_match(/\ARedis: ERR unknown command 'NOPE'/, error.message)
      redis
    end

    # (Over TCP, as on Windows, the stopped server's end resets.)
    assert_raises(IOError, Errno::EPIPE, Errno::ECONNRESET, Errno::ECONNABORTED) { redis.call("PING") }
    refute Duel::Redis::Connection.ping(File.join(@dir, "nothing.sock"))
  end

  # Every type of reply RESP2 has, each read whole: the next one, PING's,
  # is read in step. (A missing key's, a nil bulk string, was read as one
  # of a byte, and waited for it: a timeout stops the test rather than
  # hang it.)
  def test_every_type_of_reply
    shared do |env|
      redis = Duel::Redis::Connection.new(env.fetch("REDIS_URL"))
      replies, transaction = Timeout.timeout(5) do
        [
          [
            ["SET", "k", "v"], ["GET", "k"], ["SET", "e", ""], ["GET", "e"], ["SET", "b", "a\r\nb\r"], ["GET", "b"],
            ["GET", "missing"], ["INCR", "n"], ["DECRBY", "n", 3],
            ["RPUSH", "l", "a", "b"], ["LRANGE", "l", 0, -1], ["LRANGE", "missing", 0, -1], ["MGET", "k", "missing"],
            ["BLPOP", "missing", "0.01"], ["EVAL", "return {1, 'two', {3, false, {}}}", 0]
          ].map { |command| [redis.call(*command), redis.call("PING")] },
          [["MULTI"], ["SET", "k", "w"], ["INCR", "k"], ["EXEC"], ["PING"]].map { |command| redis.call(*command) }
        ]
      end

      assert_equal [
        "OK", "v", "OK", "", "OK", "a\r\nb\r",
        nil, 1, -2,
        2, %w[a b], [], ["v", nil],
        nil, [1, "two", [3, nil, []]]
      ], replies.map(&:first)
      assert_equal ["PONG"] * 15, replies.map(&:last)
      *queued, (set, incr), pong = transaction

      assert_equal ["OK", "QUEUED", "QUEUED", "OK", "PONG"], [*queued, set, pong]
      assert_instance_of RuntimeError, incr, "an error in an array: returned, not raised"
      assert_match(/\ARedis: ERR value is not an integer/, incr.message)
      assert_equal "w", redis.call("GET", "k")
    end
  end

  # The connection reads RESP2 only (it never sends HELLO): another type
  # of reply, RESP3's, closes it, as the rest of the reply can't be read.
  def test_a_reply_of_another_type
    ["_\r\n", "%1\r\n+a\r\n:1\r\n"].each do |reply|
      redis = nil
      _, closed = fake_server(reply) do |path|
        redis = Duel::Redis::Connection.new(path)
        error = assert_raises(IOError) { redis.call("HELLO", 3) }

        assert_equal "Redis: a reply of a type the connection doesn't read (RESP2 only): #{reply.lines.first.chomp}", error.message
      end

      assert closed
      assert_raises(IOError) { redis.call("PING") }
    end
  end

  # A server that hangs up mid-reply.
  def test_a_reply_cut_short
    ["", "$5\r\n", "$5\r\nab", "*2\r\n+a\r\n"].each do |reply|
      fake_server(reply, hang_up: true) do |path|
        redis = Duel::Redis::Connection.new(path)
        error = assert_raises(IOError) { redis.call("GET", "k") }

        assert_equal "Redis closed the connection", error.message
      ensure
        redis&.close
      end
    end
  end

  # A socket by URL: a Unix socket's (unix://, or a path alone), or a TCP
  # one's (redis://HOST:PORT), which sends a command at once.
  def test_a_socket_by_url
    path = File.join(@dir, "fake.sock")
    unix = UNIXServer.new(path)
    tcp = TCPServer.new("127.0.0.1", 0)
    port = tcp.addr.fetch(1)
    sockets = ["unix://#{path}", path, "redis://127.0.0.1:#{port}"].map { |url| Duel::Redis::Connection.socket(url) }

    assert_equal [UNIXSocket, UNIXSocket, TCPSocket], sockets.map(&:class)
    opened = []
    connect = TCPSocket.method(:new)
    TCPSocket.singleton_class.define_method(:new) { |*args| (opened << args) && connect.call(*args) }
    begin
      Duel::Redis::Connection.socket("redis://127.0.0.1:#{port}").close
    ensure
      TCPSocket.singleton_class.remove_method(:new)
    end

    assert_equal [["127.0.0.1", port]], opened, "to the URL's host and port"
    assert no_delay?(sockets.last), "no delay"
    assert_equal port, sockets.last.remote_address.ip_port
    assert_raises(SystemCallError, "a path, not a URL") { Duel::Redis::Connection.socket("redis://127.0.0.1:#{port}x") }
  ensure
    sockets&.each(&:close)
    unix&.close
    tcp&.close
  end

  # A redis:// URL's host and port; another's, none.
  def test_an_address
    assert_equal ["127.0.0.1", 6379], Duel::Redis::Connection.address("redis://127.0.0.1:6379")
    assert_equal ["cache", 1], Duel::Redis::Connection.address("redis://cache:1")
    ["unix:///tmp/r.sock", "/tmp/r.sock", "redis://127.0.0.1:6379/0", "redis://127.0.0.1", "xredis://a:1", "redis://a:b:1",
      "redis://a:1\n"].each do |url|
      assert_nil Duel::Redis::Connection.address(url), url
    end
  end

  # Ready only when the server answers PONG; it hangs up either way.
  def test_a_ping
    ["+PONG\r\n", "-LOADING\r\n"].each do |reply|
      ready = nil
      sent, closed = fake_server(reply) { |path| ready = Duel::Redis::Connection.ping(path) }

      assert_equal reply == "+PONG\r\n", ready
      assert_equal "PING\r\n", sent
      assert closed
    end
  end

  # Not ready where nothing listens on the socket's file (as on the
  # server's, between its bind and its listen): CRuby's refusal is an
  # Errno::ECONNREFUSED, and JRuby's an IOError.
  def test_a_ping_refused
    path = File.join(@dir, "refused.sock")
    UNIXServer.new(path).close # (its file left)

    refute Duel::Redis::Connection.ping(path)
    socket = Duel::Redis::Connection.method(:socket)
    Duel::Redis::Connection.define_singleton_method(:socket) { |_url| raise IOError, "Connection refused" }

    refute Duel::Redis::Connection.ping(path), "JRuby's"
  ensure
    Duel::Redis::Connection.define_singleton_method(:socket, socket) if socket
  end

  # Its metrics are costly to read, so a benchmark with an
  # around_iteration hook reads them only as each sample starts and
  # stops, and what the hook sends the server (deleting what each
  # iteration wrote) is learned in each worker and taken away: only the
  # iterations' commands and round trips are counted.
  def test_an_around_iteration_hook_left_out
    config = self.config
    measured = Duel::Testing.prepare(config) do |env|
      redis = Duel::Redis::Connection.new(env.fetch("REDIS_URL"))
      around = lambda do |iteration|
        iteration.call
        redis.call("DEL", "k")
      end
      Duel::Testing.measure(config, n: 20, around_iteration: around) { redis.call("SET", "k", "v") }
    end

    assert_predicate config.metrics.first, :costly?
    assert_equal [20, 20], measured.values_at("redis_commands", "redis_round_trips")
  end

  private

  # A server on a socket in @dir of its own that reads a request and
  # writes +reply+, then hangs up (+hang_up+) or waits a second for the
  # client to. Yields the socket's path; returns what it was sent, and
  # whether the client hung up.
  def fake_server(reply, hang_up: false)
    path = File.join(@dir, "fake.sock")
    server = UNIXServer.new(path)
    thread = Thread.new do
      client = server.accept
      sent = client.readpartial(1024)
      client.write(reply)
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
class RedisComparisonTest < PluginTest
  # Whole comparisons: the same code passes; code that sends Redis more
  # commands (and round trips) fails on them.
  def test_comparisons
    base = project("base", 1)
    same = Duel::Testing.compare(base, project("same", 1))

    assert_predicate same, :passed?, same.output
    assert_equal 1, same["store"].counted.fetch("redis_commands").then { |c| c.fetch("candidate") / c.fetch("n") }
    more = Duel::Testing.compare(base, project("more", 2))

    assert_equal %w[redis_commands redis_round_trips], more["store"].regressed & %w[redis_commands redis_round_trips], more.output
    assert_includes more.output, "redis_commands: 1 command → 2 commands an iteration"
    assert_includes more.output, "redis_round_trips: 1 round trip → 2 round trips an iteration"
  end
end
