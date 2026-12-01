# frozen_string_literal: true

require_relative "test_helper"
require "uri"

class PostgreSQLTest < PluginTest
  cover "Duel::PostgreSQL*"

  # Mutant runs a mutation's tests in this order (rather than at random),
  # stopping at the first that fails: those that start no server first,
  # then those on the process's shared server, then those that start
  # servers of their own, and the comparisons last.
  if defined?(Mutant)
    FIRST = %w[test_registered test_totals test_texts_read_once test_a_first_reading test_a_reading_of_none_changed test_a_reading_of_some_changed
      test_statements_gone test_details_from_what_changed test_settle test_finding_postgres test_no_postgres test_worker_limit
      test_command].freeze
    LAST = %w[test_a_server_of_the_workers_own test_stopped_with_a_client_connected test_its_options test_a_server_that_doesnt_start
      test_a_program_that_fails test_a_server_that_cant_make_its_segment test_making_a_cluster test_a_cluster_made_once test_a_server_pg_ctl_starts
      test_a_server_pg_ctl_cant_start test_a_cluster_made_with_pg_ctl test_pg_ctl_on_windows test_a_port_taken_first
      test_a_port_taken_first_without_pg_ctl test_waits_until_it_answers
      test_another_workers_server_on_its_port test_comparisons].freeze

    def self.runnable_methods
      super.sort_by { |name| [FIRST.index(name) || (FIRST.size + (LAST.index(name)&.succ || 0)), name] }
    end

    # Those that start servers of their own stop the shared one first
    # (the rest have run): a postgres takes a System V shared memory
    # segment, and macOS allows 32 in all, for mutant's processes (one
    # for each processor) to share.
    def setup
      super
      SharedServer.stop if LAST.include?(name)
    end
  end

  # Not as the plugin loads (in .duel.rb, before a worker loads its
  # version, which in pg's own repository is pg): once it's used.
  def test_loads_pg_only_when_used
    loaded = IO.popen([RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", <<~RUBY], &:read)
      require "duel/postgresql"
      before = defined?(PG)
      Duel::PostgreSQL.require_pg
      print [before.inspect, defined?(PG::Connection).inspect].join(" ")
    RUBY

    assert_equal %(nil "constant"), loaded
  end

  # What pg isn't loaded for yet, first: the server (in the runner), and
  # the plugin's connection to it (in the worker, once its version has
  # loaded).
  def test_loads_pg_before_it_uses_it
    unloaded = Class.new(StandardError)
    replacing(Duel::PostgreSQL, :require_pg, -> { raise unloaded }) do
      assert_raises(unloaded) { prepare(config) { flunk "started" } }
      assert_raises(unloaded) { Duel::Testing.in_worker(config) { flunk "connected" } }
    end
  end

  # Unix's alone: a Unix socket's, single-user mode's (which won't run
  # with an administrator's rights, as CI's Windows runners have), and
  # symbolic links and shell scripts of the tests'.
  def unix! = (skip "Unix's alone: see the pg_ctl tests" if Duel.windows?)

  def test_a_server_of_the_workers_own
    unix!
    url = prepare(config(pg_ctl: false)) do |env|
      dir = env.fetch("PGHOST")
      url = "postgres:///duel?host=#{dir}&port=5432&user=postgres"

      assert_equal url, env.fetch("DUEL_POSTGRESQL_URL")
      assert_equal url, env.fetch("DATABASE_URL")
      assert_equal "/duel", URI::RFC2396_Parser.new.parse(url).path, "a URL Rails can parse"
      assert_equal ["5432", "postgres", "duel"], env.values_at("PGPORT", "PGUSER", "PGDATABASE")
      assert_equal [%w[duel off]], query("SELECT current_database(), current_setting('fsync')")
      assert File.socket?(File.join(dir, ".s.PGSQL.5432"))
      url
    end

    refute_equal PG::PQPING_OK, PG::Connection.ping(url), "stopped with the worker"
  end

  # Stopped by INT (or with pg_ctl, its fast mode): its clients are
  # disconnected, not waited for (as TERM would, until Duel's KILL, five
  # seconds later).
  def test_stopped_with_a_client_connected
    [false, true].each do |pg_ctl|
      next if pg_ctl == false && Duel.windows?

      prepare(config(pg_ctl:)) do
        @pg = PG.connect
        @stopping = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - @stopping, :<, 4, "pg_ctl: #{pg_ctl}"
    ensure
      @pg&.close
    end
  end

  # With pg_ctl (Windows's, by default): started, and stopped with the
  # worker, by pg_ctl (here on a port of 127.0.0.1's alone, with no Unix
  # socket, as by default on Windows), its settings (the plugin's, and
  # those it's given) in its postgresql.conf, and its log in the worker's
  # directory.
  def test_a_server_pg_ctl_starts
    url = prepare(config(pg_ctl: true, tcp: true, settings: {work_mem: "5MB", search_path: "it's"})) do |env|
      url = env.fetch("DUEL_POSTGRESQL_URL")
      port = env.fetch("PGPORT")
      settings = query("SELECT current_setting('fsync'), current_setting('work_mem'), current_setting('search_path'), " \
        "current_setting('listen_addresses'), current_setting('unix_socket_directories'), current_setting('port'), " \
        "current_setting('data_directory'), (SELECT count(*) FROM pg_extension WHERE extname = 'pg_stat_statements')").first
      data, extensions = settings.pop(2)

      assert_match(/\A\d+\z/, port)
      assert_equal "postgres:///duel?host=127.0.0.1&port=#{port}&user=postgres", url
      assert_equal url, env.fetch("DATABASE_URL")
      assert_equal ["127.0.0.1", "postgres", "duel"], env.values_at("PGHOST", "PGUSER", "PGDATABASE")
      assert_equal ["off", "5MB", "it's", "127.0.0.1", "", port], settings, "the settings given (quoted), over the plugin's"
      assert_equal "data", File.basename(data), "in the worker's directory"
      assert_equal 1, Integer(extensions), "pg_stat_statements, in its database"
      assert_path_exists File.join(File.dirname(data), "postgres.log")
      url
    end

    refute_equal PG::PQPING_OK, PG::Connection.ping(url), "stopped with the worker"
  end

  # One that doesn't start fails, with the end of its log.
  def test_a_server_pg_ctl_cant_start
    error = assert_raises(Duel::Failed) do
      prepare(config(pg_ctl: true, settings: {"no_such_setting" => "1"})) { flunk "started" }
    end

    assert_match(/\Ahead-1's resource: postgres didn't start\n.*no_such_setting/m, error.message)
  end

  # Its cluster is made with pg_ctl (in a directory initdb makes itself,
  # the database and pg_stat_statements created on a server pg_ctl
  # starts there), and cached apart from one made without.
  def test_a_cluster_made_with_pg_ctl
    cache = own_cache
    databases = prepare(config(pg_ctl: true), cache:) { query("SELECT count(*) FROM pg_database WHERE datname = 'duel'") }
    built = Dir.children(cache)
    postgres = File.realpath(Duel.find_program("postgres", POSTGRES))
    key = Digest::SHA256.hexdigest("#{postgres}\0#{File.mtime(postgres).to_f}\0cluster")[0, 16]

    assert_equal [["1"]], databases
    assert_equal ["postgresql-#{Duel::PostgreSQL::VERSION}-#{key}"], built
    assert_equal ["cluster"], Dir.children(File.join(cache, built.first)), "initdb'd in a directory of its own"
    refute_path_exists File.join(cache, built.first, "cluster", "postmaster.pid"), "its server stopped"
  end

  # On Windows, by default (its copy given to the user: icacls is a fake
  # one off Windows).
  def test_pg_ctl_on_windows
    # (Duel.windows? says it's Windows: this one's is whether it is.)
    windows = Duel.method(:windows?)
    here = windows.call
    Duel.define_singleton_method(:windows?) { true }
    bin, = fake_icacls unless here
    host = with_env(bin ? {"PATH" => [bin, ENV.fetch("PATH")].join(File::PATH_SEPARATOR), "USERNAME" => "someone"} : {}) do
      prepare(config) { |env| env.fetch("PGHOST") }
    end

    assert_equal "127.0.0.1", host
    assert_path_exists File.join(@dir, "icacls.args"), "its copy given to the user" unless here
  ensure
    Duel.define_singleton_method(:windows?, windows)
  end

  def test_its_options
    config = config(server: File.join(POSTGRES, "postgres"), settings: {work_mem: "5MB", jit: "on"}, env: %w[PRIMARY_URL],
      sql: "CREATE TABLE items (id int); INSERT INTO items VALUES (1), (2)")
    prepare(config) do |env|
      assert_equal %w[DUEL_POSTGRESQL_URL PGDATABASE PGHOST PGPORT PGUSER PRIMARY_URL], env.keys.sort
      assert_equal !Duel.windows?, File.directory?(env.fetch("PGHOST")), "by default, on a Unix socket, but on Windows on a port"
      assert_equal env.fetch("DUEL_POSTGRESQL_URL"), env.fetch("PRIMARY_URL")
      assert_equal [["5MB", "on", "2"]], query("SELECT current_setting('work_mem'), current_setting('jit'), (SELECT count(*) FROM items)"),
        "the settings given, over the plugin's"
    end
  end

  def test_a_server_that_doesnt_start
    unix!
    error = assert_raises(Duel::Failed) do
      prepare(config(pg_ctl: false, settings: {"no_such_setting" => "1"})) { flunk "started" }
    end

    assert_match(/\Ahead-1's resource: postgres exited before it was ready\n.*no_such_setting/m, error.message)
  end

  # One that can't make its System V shared memory segment (there are
  # too few: macOS allows 32) says to run fewer workers, with its log.
  def test_a_server_that_cant_make_its_segment
    unix!
    cache = own_cache
    bin = File.join(@dir, "bin")
    FileUtils.mkdir_p(bin)
    # (The cluster's made in single-user mode, by the real one: only the
    # worker's server can't start.)
    File.write(File.join(bin, "postgres"), "#!/bin/sh\n[ \"$1\" = --single ] && exec #{File.join(POSTGRES, "postgres")} \"$@\"\n" \
      "echo 'FATAL:  could not create shared memory segment: No space left on device' >&2\nexit 1\n")
    File.write(File.join(bin, "initdb"), "#!/bin/sh\nexec #{File.join(POSTGRES, "initdb")} \"$@\"\n")
    %w[postgres initdb].each { |program| File.chmod(0o755, File.join(bin, program)) }
    error = assert_raises(Duel::Failed) { prepare(config(server: File.join(bin, "postgres"), pg_ctl: false), cache:) { flunk "started" } }

    said = "head-1's resource: postgres couldn't make its System V shared memory segment, which each server takes one of " \
      "(macOS allows 32 in all): run fewer workers at once (--processes, DUEL_PROCESSES or c.processes, and --jobs)\n"

    assert_match(/\A#{Regexp.escape(said)}.*FATAL:  could not create shared memory segment: No space left on device\n\z/m, error.message,
      "with its log's end")
  end

  # No postgres on the PATH, or at the path given.
  def test_no_postgres
    error = replacing(Duel::PostgreSQL::Cluster, :programs, ->(_) {}) do
      assert_raises(Duel::Failed) { prepare(config) { flunk "started" } }
    end

    assert_equal "head-1's resource: no postgres on the PATH (give postgres's path as server:, or DUEL_POSTGRESQL_SERVER)", error.message
    nowhere = File.join(@dir, "nowhere", "postgres")
    error = assert_raises(Duel::Failed) { prepare(config(server: nowhere)) { flunk "started" } }

    assert_equal "head-1's resource: no #{nowhere} (give postgres's path as server:, or DUEL_POSTGRESQL_SERVER)", error.message
  end

  # A server listens on a port of 127.0.0.1's alone, with tcp: (by
  # default where there are no Unix sockets: Windows), whoever starts it.
  def test_a_server_on_a_port
    unix!
    prepare(config(tcp: true, pg_ctl: false)) do |env|
      assert_equal "127.0.0.1", env.fetch("PGHOST")
      assert_equal [["127.0.0.1", "", env.fetch("PGPORT")]],
        query("SELECT current_setting('listen_addresses'), current_setting('unix_socket_directories'), current_setting('port')")
    end
  end

  # A port taken before its server listens on it (as another process may
  # take one, on Windows) is given up for another: the one pg_ctl starts
  # the cluster's server on as it's built, and the worker's.
  def test_a_port_taken_first
    Duel::Testing.taking_ports(0, 2) do |given|
      prepare(config(pg_ctl: true, tcp: true), cache: File.join(@dir, "cache")) do |env|
        assert_equal 4, given.size, "two tries each"
        assert_equal given.last.to_s, env.fetch("PGPORT")
        data = query("SELECT current_setting('port'), current_setting('data_directory')").first

        assert_equal given.last.to_s, data.shift
        assert_match Duel::Resource::PORT_TAKEN, File.read(File.join(File.dirname(data.first), "postgres.log")), "what the first try said"
      end
    end
  end

  # And a server postgres's own: started again, the one that failed
  # forgotten.
  def test_a_port_taken_first_without_pg_ctl
    unix!
    Duel::Testing.taking_ports(0) do |given|
      prepare(config(tcp: true, pg_ctl: false)) do |env|
        assert_equal [2, given.last.to_s], [given.size, env.fetch("PGPORT")]
        assert_equal [[given.last.to_s]], query("SELECT current_setting('port')")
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
    unix!
    prepare(config(tcp: true, pg_ctl: false)) do |other|
      given_first(Integer(other.fetch("PGPORT"))) do |given|
        prepare(config(tcp: true, pg_ctl: false)) { |env| assert_equal [2, given.last.to_s], [given.size, env.fetch("PGPORT")] }
      end
      url = other.fetch("DUEL_POSTGRESQL_URL")

      assert_equal PG::PQPING_OK, PG::Connection.ping(url), "the other's, still there"
    end
  end

  # It waits until the server answers, too.
  def test_waits_until_it_answers
    unix!
    answers = PG::Connection.method(:ping)
    asked = 0
    ping = lambda do |url|
      asked += 1
      (asked > 1) ? answers.call(url) : PG::PQPING_REJECT
    end

    replacing(PG::Connection, :ping, ping) { prepare(config(tcp: true, pg_ctl: false)) { assert_operator asked, :>=, 2 } }
  end

  # A server's ready when its postmaster.pid, which it makes before it has
  # its port, says so.
  def test_a_server_thats_ready
    file = File.join(FileUtils.mkdir_p(File.join(@dir, "pid")).first, "postmaster.pid")
    ready = ->(text) { File.write(file, text) && Duel::PostgreSQL::Cluster.ready?(File.dirname(file)) }

    refute Duel::PostgreSQL::Cluster.ready?(File.dirname(file)), "none"
    refute ready.call(""), "not written yet"
    refute ready.call("123\n/data\n1796143182\n51073\n\n"), "not listening yet"
    refute ready.call("123\n/data\n1796143182\n51073\n\n127.0.0.1\n 1 2\nstarting\n")
    assert ready.call("123\n/data\n1796143182\n51073\n\n127.0.0.1\n 1 2\nready   \n")
    refute ready.call("ready\n/data\nstopping\n"), "its last line"
  end

  # A server's programs: the real directory of the postgres on the PATH
  # (the initdb on the PATH may be another version's), or at a path, or
  # of the newest Debian's.
  def test_a_servers_programs
    unix!
    bin = File.realpath(POSTGRES)
    linked = linked_bin
    File.write(File.join(@dir, "postgres"), "") # (not a program)
    %w[9 10 16 latest].each { |version| FileUtils.mkdir_p(File.join(@dir, "lib", version, "bin")) }
    debian = File.join(@dir, "lib", "*", "bin")
    nothing = File.join(@dir, "nothing", "*")
    programs = Duel::PostgreSQL::Cluster.method(:programs)

    assert_equal bin, programs.call("postgres", [@dir, linked].join(File::PATH_SEPARATOR), debian: nothing), "the real directory"
    assert_equal bin, programs.call(File.join(linked, "postgres"), @dir, debian:), "a path's"
    assert_equal File.join(@dir, "lib", "16", "bin"), programs.call("postgres", @dir, debian:), "the newest Debian's"
    assert_nil programs.call(File.join(@dir, "postgres"), @dir, debian:), "but for a name"
    assert_nil programs.call("postgres", @dir, debian: nothing)
    with_env("PATH" => linked) { assert_equal bin, programs.call("postgres", debian: nothing), "the PATH's" }
    with_env("PATH" => nil) { assert_equal File.join(@dir, "lib", "16", "bin"), programs.call("postgres", debian:), "no PATH" }
    patterns = []
    replacing(Dir, :[], ->(pattern) { [].tap { patterns << pattern } }) { programs.call("postgres", @dir) }

    assert_equal ["/usr/lib/postgresql/*/bin"], patterns, "Debian's, by default"
  end

  # A server's programs by its .exe, as Windows's are, whatever it's
  # called.
  def test_a_servers_programs_by_its_exe
    bin = FileUtils.mkdir_p(File.join(@dir, "windows", "bin")).first
    %w[postgres.exe postgres16.bat].each { |name| File.write(File.join(bin, name), "") and FileUtils.chmod(0o755, File.join(bin, name)) }
    nothing = File.join(@dir, "nothing", "*")

    exe(".exe") do
      assert_equal [File.realpath(bin)] * 4, [Duel::PostgreSQL::Cluster.programs("postgres", bin, debian: nothing),
        Duel::PostgreSQL::Cluster.programs(File.join(bin, "postgres"), debian: nothing), Duel::PostgreSQL::Cluster.programs(File.join(bin, "postgres.exe")),
        Duel::PostgreSQL::Cluster.programs("postgres16.bat", bin, debian: nothing)]
    end
    exe(".cmd") { assert_nil Duel::PostgreSQL::Cluster.programs("postgres", bin, debian: nothing), "nothing there" }
  end

  # pg_ctl starts the servers by default on Windows (where postgres won't
  # run with an administrator's rights), and nowhere else.
  def test_pg_ctl_by_default_on_windows
    windows = Duel.method(:windows?)
    made = [true, false].map do |here|
      Duel.define_singleton_method(:windows?) { here }
      given = nil
      config = config(tcp: true)
      replacing(Duel::PostgreSQL::Cluster, :new, ->(*, pg_ctl:) { throw(:made, given = pg_ctl) }) { catch(:made) { prepare(config) { flunk "started" } } }
      given
    end

    assert_equal [true, false], made
  ensure
    Duel.define_singleton_method(:windows?, windows)
  end

  # A cluster's made for postgres by EXE's name (postgres.exe, on
  # Windows), and by a cache key of its own without pg_ctl.
  def test_a_cluster_for_postgres_by_its_exe
    unix!
    bin = FileUtils.mkdir_p(File.join(@dir, "windows")).first
    File.symlink(File.join(POSTGRES, "postgres"), File.join(bin, "postgres.exe"))
    resource = Duel::Resource.new(File.join(@dir, "resource"), "head-1", @dir, timeout: 60, cache: own_cache)
    postgres = File.realpath(File.join(POSTGRES, "postgres"))
    key = Digest::SHA256.hexdigest("#{postgres}\0#{File.mtime(postgres).to_f}")[0, 16]

    assert_equal "postgresql-#{Duel::PostgreSQL::VERSION}-#{key}", exe(".exe") { Duel::PostgreSQL::Cluster.new(resource, bin).send(:key) }
  end

  # The first worker's cluster is initdb'd (Resource#cached); the others
  # copy it. It's made for the real postgres (by its path and time), of
  # server: (~ expanded), wherever the PATH's is.
  def test_a_cluster_made_once
    unix!
    linked_bin
    config = config(server: "~/linked/postgres", pg_ctl: false)
    cache = own_cache
    made = with_env("HOME" => @dir, "PATH" => "/usr/bin:/bin", "LC_ALL" => "en_US.UTF-8") do
      prepare(config, cache:, name: "base-1") do |env|
        assert_path_exists File.join(env.fetch("PGHOST"), "single.sql"), "in the worker's directory"
        assert_equal [%w[C C]], query("SELECT datcollate, datctype FROM pg_database WHERE datname = current_database()"),
          "the C locale, whatever the environment's"
        File.read(File.join(env.fetch("PGHOST"), "initdb.log"))
      end
    end
    clusters = Dir.children(cache)
    postgres = File.realpath(File.join(POSTGRES, "postgres"))
    key = Digest::SHA256.hexdigest("#{postgres}\0#{File.mtime(postgres).to_f}")[0, 16]

    assert_includes made, "Sync to disk skipped", "initdb'd, with --no-sync"
    assert_equal ["postgresql-#{Duel::PostgreSQL::VERSION}-#{key}"], clusters
    with_env("HOME" => @dir) do
      prepare(config, cache:) do |env|
        refute_path_exists File.join(env.fetch("PGHOST"), "initdb.log")
        assert_equal 0o700, File.stat(File.join(env.fetch("PGHOST"), "data")).mode & 0o777
        assert_equal [["1"]], query("SELECT count(*) FROM pg_extension WHERE extname = 'pg_stat_statements'")
      end
    end

    assert_equal clusters, Dir.children(cache), "copied, not made again"
  end

  # A cluster is made (initdb'd, then the database and pg_stat_statements
  # created in it, in single-user mode) in a cache of the test's own,
  # empty, so it's made here whatever other tests have built. A statement
  # that fails in single-user mode fails it (exit_on_error).
  def test_making_a_cluster
    unix!
    resource = Duel::Resource.new(File.join(@dir, "resource"), "head-1", @dir, timeout: 60, cache: own_cache)
    cluster = Duel::PostgreSQL::Cluster.new(resource, POSTGRES)
    data = File.join(@dir, "data")
    cluster.create(data)
    shown = single_user(data, "SELECT extname FROM pg_extension WHERE extname = 'pg_stat_statements'")

    assert_includes shown, 'extname = "pg_stat_statements"', "the database, with pg_stat_statements"
    error = assert_raises(Duel::Failed) { cluster.send(:single, data, "duel", "SELECT no_such_column") }

    assert_match(/\Ahead-1's resource: postgres exited with 1\n.*no_such_column/m, error.message)
    assert_equal "SELECT no_such_column\n", File.read(File.join(@dir, "resource", "single.sql"))
  end

  # On Windows, a cluster's copy is given to the user (see
  # Cluster.grant), with icacls. Elsewhere, nothing's run.
  def test_a_copy_given_to_the_user
    unix!
    resource = Duel::Resource.new(File.join(@dir, "resource"), "head-1", @dir, timeout: 60, cache: own_cache)
    bin, args = fake_icacls
    with_env("PATH" => [bin, ENV.fetch("PATH")].join(File::PATH_SEPARATOR), "USERNAME" => "someone") do
      Duel::PostgreSQL::Cluster.grant(resource, "data", windows: false)

      refute_path_exists args, "not off Windows"
      Duel::PostgreSQL::Cluster.grant(resource, "data", windows: true)
    end

    assert_equal "data /grant someone:(OI)(CI)F /T /Q\n", File.read(args)
  end

  # (server:, or DUEL_POSTGRESQL_SERVER.)
  def test_a_program_that_fails
    unix!
    cache = own_cache # (this postgres's cluster would be copied)
    bin = File.join(@dir, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "postgres"), "#!/bin/sh\nexec #{File.join(POSTGRES, "postgres")} \"$@\"\n")
    File.write(File.join(bin, "initdb"), "#!/bin/sh\necho \"initdb: can't\"\nexit 1\n")
    %w[postgres initdb].each { |program| File.chmod(0o755, File.join(bin, program)) }
    server = File.join(bin, "postgres")
    [config(server:), with_env("DUEL_POSTGRESQL_SERVER" => server) { config }].each do |config|
      error = assert_raises(Duel::Failed) { prepare(config, cache:) { flunk "started" } }

      assert_equal "head-1's resource: initdb exited with 1\ninitdb: can't\n", error.message
      assert_empty Dir.children(cache), "nothing left behind"
    end
  end

  def test_measures_what_postgres_did
    config = self.config
    measured, nothing = shared_worker(config) do
      pg = PG.connect
      pg.exec("CREATE TABLE items (id int PRIMARY KEY, name text); INSERT INTO items SELECT g, 'n' FROM generate_series(1, 500) g")
      [Duel::Testing.measure(config) do
        3.times { |i| pg.exec_params("SELECT name FROM items WHERE id = $1", [i]) }
        pg.exec("UPDATE items SET name = 'm' WHERE id <= 10")
      end, Duel::Testing.measure(config) {}]
    ensure
      pg&.close
    end

    assert_equal [["postgresql_queries", :counted, "query", "queries", 1, true], ["postgresql_rows", :counted, "row", "rows", 1, true],
      ["postgresql_blocks", :timed, "block", "blocks", 1, true], ["postgresql_time", :timed, "µs", "µs", 1000, false]],
      config.metrics.first.settings.map { |name, s| [name, *s.values_at(:kind, :unit, :plural, :unit_ns, :across)] }
    assert_equal 4, measured.fetch("postgresql_queries"), "the readings' own left out"
    assert_equal 2 + 10, measured.fetch("postgresql_rows"), "ids 1 and 2, and the 10 updated"
    assert_operator measured.fetch("postgresql_blocks"), :>, 0
    assert_operator measured.fetch("postgresql_time"), :>, 0
    assert_equal({"postgresql_queries" => 0, "postgresql_rows" => 0, "postgresql_blocks" => 0, "postgresql_time" => 0}, nothing)
  end

  # What's untimed isn't measured, but what's measured before it is.
  def test_untimed
    config = self.config
    measured = shared do
      pg = PG.connect
      Duel::Testing.measure(config) do |sample|
        pg.exec("SELECT 1")
        sample.untimed { Duel::PostgreSQL.execute("SELECT 2, 3") }
        pg.exec("SELECT 1")
      end
    ensure
      pg&.close
    end

    assert_equal 2, measured.fetch("postgresql_queries")
    assert_equal 2, measured.fetch("postgresql_rows")
  end

  # A regression is explained by the statements that did the most of it,
  # in the sample but its untimed blocks: how many times each ran an
  # iteration, and each one's share of the rest.
  def test_details
    config = self.config
    shared_worker(config) do
      Duel::PostgreSQL.execute("CREATE TABLE items (id int, name text); INSERT INTO items SELECT g, 'n' FROM generate_series(1, 5000) g")
      pg = PG.connect
      iterations = 0
      details = Duel::Testing.measure(config, n: 2) do |sample|
        first = (iterations += 1) == 1
        pg.exec("SELECT 2") if first
        sample.untimed { Duel::PostgreSQL.execute("SELECT 1") }
        pg.exec("SELECT name FROM items WHERE id = 7")
        unless first
          pg.exec("SELECT 1 AS #{"a" * 40}, 2 AS #{"b" * 40}") # (shortened)
          pg.exec("SELECT 1 WHERE false")
        end
      end.details

      assert_equal %w[postgresql_queries postgresql_rows postgresql_blocks postgresql_time], details.keys
      long = "SELECT $1 AS #{"a" * 40}, $2 AS #{"b" * 18}…"

      assert_equal "an iteration: 1× SELECT name FROM items WHERE id = $1; 0.5× SELECT $1; 0.5× #{long}",
        details.fetch("postgresql_queries"), "what's before the untimed block, not the untimed one's"
      assert_equal "SELECT name FROM items WHERE id = $1 (50%); SELECT $1 (25%); #{long} (25%)", details.fetch("postgresql_rows")
      assert_match(/\ASELECT name FROM items WHERE id = \$1 \([\d.]+%\)/, details.fetch("postgresql_blocks"), "the scan's the most")
      assert_match(/SELECT name FROM items WHERE id = \$1 \([\d.]+%\)/, details.fetch("postgresql_time"))
      details = Duel::Testing.measure(config) { pg.exec("SELECT 1 WHERE false") }.details

      assert_equal({"postgresql_queries" => "an iteration: 1× SELECT $1 WHERE $2"}, details.slice("postgresql_queries", "postgresql_rows"))
      assert_empty Duel::Testing.measure(config) {}.details, "nothing: the readings are left out"
    ensure
      pg&.close
    end
  end

  # A scan reads every block of a table; an index, a few.
  def test_blocks_tell_a_missing_index
    shared_worker do
      pg = PG.connect
      pg.exec("CREATE TABLE items (id int, name text); INSERT INTO items SELECT g, repeat('n', 100) FROM generate_series(1, 5000) g")
      statements = Duel::PostgreSQL::Statements.new(@connection)
      find = lambda do
        pg.exec("SELECT name FROM items WHERE id = 7") # (planned)
        before = statements.read.first
        pg.exec("SELECT name FROM items WHERE id = 7")
        statements.read.first.fetch("postgresql_blocks") - before.fetch("postgresql_blocks")
      end
      scan = find.call
      pg.exec("CREATE INDEX ON items (id)")

      assert_operator scan, :>, 10 * find.call
    ensure
      pg&.close
    end
  end

  # The helpers need only the worker's environment: they open a
  # connection of their own.
  def test_for_benchmarks
    shared do |env|
      Duel::PostgreSQL.execute("CREATE TABLE items (id serial PRIMARY KEY, name text); INSERT INTO items (name) VALUES ('a')")

      assert_equal env.fetch("DUEL_POSTGRESQL_URL"), Duel::PostgreSQL.url
      assert_equal [["1", "a"]], query("SELECT * FROM items")
      Duel::PostgreSQL.reset
      Duel::PostgreSQL.execute("INSERT INTO items (name) VALUES ('b')")

      assert_equal [["1", "b"]], query("SELECT * FROM items"), "emptied, its sequence restarted"
    end
  end

  # While a benchmark is measured, what the helpers run would be
  # counted: they fail, and run nothing.
  def test_helpers_measured
    config = self.config
    shared do
      Duel::PostgreSQL.execute("CREATE TABLE items (id int); INSERT INTO items VALUES (1)")
      error = assert_raises(Duel::Error) { Duel::Testing.measure(config) { Duel::PostgreSQL.execute("DELETE FROM items") } }

      assert_equal "Duel::PostgreSQL.execute: in setup or untimed only (it would be counted)", error.message
      error = assert_raises(Duel::Error) { Duel::Testing.measure(config) { Duel::PostgreSQL.reset } }

      assert_equal "Duel::PostgreSQL.reset: in setup or untimed only (it would be counted)", error.message
      assert_equal [["1"]], query("SELECT count(*) FROM items")
      Duel::Testing.measure(config) { |sample| sample.untimed { Duel::PostgreSQL.reset } }

      assert_equal [["0"]], query("SELECT count(*) FROM items")
    end
  end

  # Their connections are closed once they've run. (Asked over one
  # connection, kept open: one for each look would leave a backend
  # exiting, counted by the next, as each closed.)
  def test_helpers_connections
    shared do
      GC.disable # (a connection left open would be closed when it's collected)
      Duel::PostgreSQL.execute("SELECT 1")
      pg = PG.connect
      others = "SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend' AND pid != pg_backend_pid()"
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      sleep 0.01 until (count = pg.exec(others).values) == [["0"]] || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      assert_equal [["0"]], count, "only the one asking"
    ensure
      pg&.close
      GC.enable
    end
  end

  def test_reset_with_no_tables
    shared { assert_equal PG::PGRES_COMMAND_OK, Duel::PostgreSQL.reset.result_status }
  end

  # The plugin's connection (what c.use returns) is opened in workers
  # (Config#in_worker), not by the runner, which loads .duel.rb too, and
  # closed as they end.
  def test_outside_a_worker
    connection = shared_worker(config) { @connection.value }

    assert_predicate connection, :finished?
    error = assert_raises(Duel::Error) { @connection.value }

    assert_match(/made in each worker only/, error.message)
  end

  # The plugin registers itself, as c.use :postgresql finds it, and is
  # configured once (one server for each worker), however many times it's
  # used: what it returns is its connection, each worker's.
  def test_registered
    config = Duel::Config.new(@dir)
    connection = config.use(:postgresql)

    assert_same Duel::PostgreSQL, Duel.plugins.fetch(:postgresql)
    assert_instance_of Duel::InWorker, connection
    assert_same connection, config.use(:postgresql)
    assert_equal [1, 1, [:postgresql]], [config.prepares.fetch(:worker).size, config.metrics.size, config.plugins]
  end

  # Where System V shared memory segments are few (macOS allows 32, and
  # each server takes one), half of those not in use, for Duel to run no
  # more workers' servers at once than that: none where sysctl says
  # nothing of them (on Linux, which allows thousands) or isn't there.
  def test_worker_limit
    said = {%w[sysctl -n kern.sysv.shmmni] => "32\n",
            %w[ipcs -m] => "IPC status from <running system>\nT ID KEY MODE OWNER GROUP\nShared Memory:\nm 65536 0x0767 --rw------- me staff\n" \
              "m 3 0x3e95 --rw------- me staff\n\n"}
    replacing(Duel::PostgreSQL, :command, ->(command) { said.fetch(command) }) do
      assert_equal 15, Duel::PostgreSQL.worker_limit, "half of 32, less the 2 in use"
      assert_equal 15, Duel::Config.new(@dir).tap { |config| config.use(:postgresql) }.worker_limit, "Duel's, for its workers"
      said[%w[sysctl -n kern.sysv.shmmni]] = ""

      assert_nil Duel::PostgreSQL.worker_limit
    end
  end

  # What a command prints (not to stderr), or nothing where it isn't there.
  def test_command
    ruby = RbConfig.ruby
    out, err = capture_subprocess_io do
      assert_equal "said", Duel::PostgreSQL.command([ruby, "-e", "warn 'muttered'; print 'said'"])
    end

    assert_equal ["", ""], [out, err], "nothing of stderr's"
    assert_equal "", Duel::PostgreSQL.command(%w[no_such_program_anywhere])
  end

  # Statements' numbers, added up, and by measure: time in µs.
  def test_sums
    assert_equal [2, 2, 8, 4500], Duel::PostgreSQL::Statements.sum([[1, 2, 3, 4000], [1, 0, 5, 500]])
    assert_equal [0, 0, 0, 0], Duel::PostgreSQL::Statements.sum([])
    assert_equal({"postgresql_queries" => 2, "postgresql_rows" => 2, "postgresql_blocks" => 8, "postgresql_time" => 4.5},
      Duel::PostgreSQL::Statements.by_measure([2, 2, 8, 4500]))
    assert_equal({"postgresql_queries" => 0, "postgresql_rows" => 0, "postgresql_blocks" => 0, "postgresql_time" => 0.0},
      Duel::PostgreSQL::Statements.by_measure([0, 0, 0, 0]))
  end

  # Each statement's numbers, by query id: time in ns (pg_stat_statements
  # has it in ms).
  def test_statements
    shared_worker do
      # (Twice, 3 rows each: its calls and rows aren't its index.)
      2.times { query("SELECT pg_sleep(0.01), generate_series(1, 3)") }
      id, blocks, ms = query(<<~SQL).first
        SELECT queryid, sum(shared_blks_hit + shared_blks_read), sum(total_plan_time + total_exec_time)
        FROM pg_stat_statements WHERE query = 'SELECT pg_sleep($1), generate_series($2, $3)' GROUP BY queryid
      SQL
      numbers = Duel::PostgreSQL::Statements.new(@connection).read.last.numbers.fetch(id)

      assert_equal [2, 6, Integer(blocks), (Float(ms) * 1_000_000).round], numbers
      assert_instance_of Integer, numbers.last
      assert_equal({id => "SELECT pg_sleep($1), generate_series($2, $3)"}, Duel::PostgreSQL.texts(@connection.value, [id]))
    end
  end

  # Statements' texts are read once each, and only of those that did
  # something; one with none (gone from pg_stat_statements) shows its
  # query id.
  def test_texts_read_once
    read = []
    statements = Duel::PostgreSQL::Statements.new(Data.define(:value).new(:connection))
    started = reading({"1" => [1, 1, 1, 1], "2" => [2, 2, 2, 2]})
    stretches = [[started, reading({"1" => [3, 1, 2, 3], "2" => [2, 2, 2, 2], "9" => [1, 0, 0, 0]})]]
    texts = ->(_connection, ids) { read << ids and ids.grep_v("9").to_h { |id| [id, "SELECT  #{id}\n  FROM t"] } }
    replacing(Duel::PostgreSQL, :texts, texts) do
      assert_equal({"postgresql_queries" => "an iteration: 1× SELECT 1 FROM t; 0.5× 9", "postgresql_blocks" => "SELECT 1 FROM t (100%)",
                    "postgresql_time" => "SELECT 1 FROM t (100%)"}, statements.details(stretches, 2))
      assert_equal({"postgresql_queries" => "an iteration: 1× SELECT 1 FROM t"},
        statements.details([[started, reading({"1" => [2, 1, 1, 1]})]], 1))
    end

    assert_equal [%w[1 9]], read
  end

  # A first reading makes every statement's numbers: time in ns, and
  # all told in µs.
  def test_a_first_reading
    totals, first = reader(ROWS.dup).call

    assert_equal({"postgresql_queries" => 4 + BIG, "postgresql_rows" => 5, "postgresql_blocks" => 6, "postgresql_time" => 1250.0}, totals)
    assert_equal({"1" => [1, 2, 3, 500_000], "2" => [1, 1, 1, 250_000], "3" => [1, 1, 1, 250_000], "4" => [1, 1, 1, 250_000],
                  "5" => [BIG, 0, 0, 0]}, first.numbers)
    assert_equal [{}, %w[1 2 3 4 5]], [first.previous, first.changed]
    assert_predicate first.numbers, :frozen?
  end

  # A reading of none changed shares the last one's numbers, Hash and
  # all.
  def test_a_reading_of_none_changed
    rows = ROWS.dup
    read = reader(rows)
    _, first = read.call
    rows["5"] = [2**70, 0, 0, 0.0] # (another Integer, the same)
    totals, same = read.call

    assert_equal [4 + BIG, 1250.0], totals.values_at("postgresql_queries", "postgresql_time")
    assert_same first.numbers, same.numbers
    assert_same first.numbers, same.previous
    assert_empty same.changed
  end

  # A reading makes numbers only for the statements that changed since
  # the last one (in any measure, or new), and shares the rest: the last
  # one's are left as they were. The totals are kept up as they change.
  def test_a_reading_of_some_changed
    rows = ROWS.dup
    read = reader(rows)
    _, first = read.call
    rows.merge!("1" => [2, 2, 3, 0.5], "2" => [1, 3, 1, 0.25], "3" => [1, 1, 4, 0.25], "4" => [1, 1, 1, 0.75], "6" => [0, 0, 0, 0.0])
    totals, changed = read.call

    assert_equal({"postgresql_queries" => 5 + BIG, "postgresql_rows" => 7, "postgresql_blocks" => 9, "postgresql_time" => 1750.0}, totals)
    assert_equal [%w[1 2 3 4 6], first.numbers], [changed.changed, changed.previous], "each in one measure, or new"
    assert_equal({"1" => [2, 2, 3, 500_000], "2" => [1, 3, 1, 250_000], "3" => [1, 1, 4, 250_000], "4" => [1, 1, 1, 750_000],
                  "5" => [BIG, 0, 0, 0], "6" => [0, 0, 0, 0]}, changed.numbers)
    assert_same first.numbers.fetch("5"), changed.numbers.fetch("5")
    assert_equal [1, 2, 3, 500_000], first.numbers.fetch("1"), "the last reading's left as it was"
    assert_predicate changed.numbers, :frozen?
  end

  # Statements gone from pg_stat_statements (the oldest, past its max, or
  # every one, reset) are forgotten, and their numbers with them.
  def test_statements_gone
    rows = ROWS.dup
    read = reader(rows)
    _, first = read.call
    rows.delete("5")
    rows.delete("1")
    rows["7"] = [1, 1, 1, 0.5]
    totals, gone = read.call

    assert_equal({"postgresql_queries" => 4, "postgresql_rows" => 4, "postgresql_blocks" => 4, "postgresql_time" => 1250.0}, totals)
    assert_equal [%w[2 3 4 7], %w[7], first.numbers], [gone.numbers.keys, gone.changed, gone.previous]
    rows.delete("7")
    totals, = read.call

    assert_equal({"postgresql_queries" => 3, "postgresql_rows" => 3, "postgresql_blocks" => 3, "postgresql_time" => 750.0}, totals)
  end

  # What a sample's statements did is told from what changed in each of
  # its stretches: of a reading right after the stretch's first, those it
  # says changed, and of another, every one.
  def test_details_from_what_changed
    statements = Duel::PostgreSQL::Statements.new(Data.define(:value).new(:connection))
    before = {"1" => [1, 1, 1, 1], "2" => [1, 1, 1, 1]}.freeze
    after = {"1" => [2, 1, 1, 1], "2" => [3, 1, 1, 1]}
    texts = ->(_connection, ids) { ids.to_h { |id| [id, "SELECT #{id}"] } }
    replacing(Duel::PostgreSQL, :texts, texts) do
      assert_equal({"postgresql_queries" => "an iteration: 1× SELECT 1"},
        statements.details([[reading(before), reading(after, before, %w[1])]], 1), "right after: what it says changed")
      assert_equal({"postgresql_queries" => "an iteration: 2× SELECT 2; 1× SELECT 1"},
        statements.details([[reading(before), reading(after, before.dup, %w[1])]], 1), "after another: every one")
      later = {"1" => [5, 1, 1, 1], "2" => [3, 1, 1, 1]}

      assert_equal({"postgresql_queries" => "an iteration: 4× SELECT 1"},
        statements.details([[reading(before), reading(after, before, %w[1])], [reading(after), reading(later, after, %w[1])]], 1),
        "every stretch's, added up")
    end
  end

  # Whole comparisons: the same code passes; code that sends PostgreSQL
  # more queries fails on them (and the rows they return).
  def test_comparisons
    base = project("base", 1)
    same = Duel::Testing.compare(base, project("same", 1), timeout: 120.0)

    assert_predicate same, :passed?, same.output
    assert_equal 1, same["find"].counted.fetch("postgresql_queries").then { |c| c.fetch("candidate") / c.fetch("n") }
    more = Duel::Testing.compare(base, project("more", 2), timeout: 120.0)

    assert_equal %w[postgresql_queries postgresql_rows], more["find"].regressed & %w[postgresql_queries postgresql_rows], more.output
    assert_includes more.output, "postgresql_queries: 1 query → 2 queries an iteration"
    assert_includes more.output, "postgresql_queries (candidate): an iteration: 2× SELECT id FROM items WHERE id = $1", "explained"
    assert_includes more.output, "postgresql_queries (baseline): an iteration: 1× SELECT id FROM items WHERE id = $1"
  end

  # Its metrics are costly to read, so a benchmark with an
  # around_iteration hook reads them only as each sample starts and
  # stops, and what the hook sends the server (a transaction's BEGIN and
  # ROLLBACK, rolling back what each iteration wrote) is learned in each
  # worker and taken away: only the iterations' queries and rows are
  # counted.
  def test_an_around_iteration_hook_left_out
    config = self.config
    measured = worker(config) do
      pg = PG.connect
      pg.exec("CREATE TABLE items (id int)")
      around = lambda do |iteration|
        pg.exec("BEGIN")
        iteration.call
        pg.exec("ROLLBACK")
      end
      Duel::Testing.measure(config, n: 20, around_iteration: around) { pg.exec("INSERT INTO items VALUES (1), (2)") }
    ensure
      pg&.close
    end

    assert_predicate config.metrics.first, :costly?
    assert_equal [20, 40], measured.values_at("postgresql_queries", "postgresql_rows")
  end

  # An iteration's last query, sent with the extended protocol (as
  # Active Record sends every one) inside an around_iteration hook's
  # transaction, is counted as the iteration's: PostgreSQL would count it
  # only as the hook's next statement (its ROLLBACK) ran, and it would be
  # learned as the hook's, and taken away. The hook's own BEGIN,
  # SAVEPOINT and ROLLBACK aren't counted. A connection closed, or in a
  # failed transaction, is left alone.
  def test_an_iterations_query_in_a_transaction
    config = self.config
    measured = shared_worker(config) { |env| in_a_transaction(env) { |measure| measure.call(config) } }

    assert_predicate config.metrics.first, :costly?
    assert_equal [20, 40], measured.values_at("postgresql_queries", "postgresql_rows")
  end

  # So it is with a metric read around each iteration, not costly to
  # read: what's read as each iteration ends counts its last query.
  def test_an_iterations_query_in_a_transaction_paused
    config = self.config
    measured = shared_worker(config) do |env|
      statements = Duel::PostgreSQL::Statements.new(@connection)
      config.metrics.clear
      config.metric(Duel::PostgreSQL::METRICS) { statements.read }
      in_a_transaction(env) { |measure| measure.call(config) }
    end

    refute_predicate config.metrics.first, :costly?
    assert_equal [20, 40], measured.values_at("postgresql_queries", "postgresql_rows")
  end

  # Each of the process's connections in a transaction has its unnamed
  # portal closed (with libpq 17's Close, or before it, an empty query):
  # none closed, outside a transaction, busy, or in a failed one.
  def test_settle
    sent = []
    connection = Struct.new(:name, :finished?, :transaction_status) do
      define_method(:exec_params) { |sql, params| sent << [name, :exec_params, sql, params] }
    end
    closing = Class.new(connection) { define_method(:close_portal) { |portal| sent << [name, :close_portal, portal] } }
    connections = [connection.new(:closed, true, PG::PQTRANS_INTRANS), connection.new(:idle, false, PG::PQTRANS_IDLE),
      connection.new(:busy, false, PG::PQTRANS_ACTIVE), connection.new(:failed, false, PG::PQTRANS_INERROR),
      # (A status equal to PQTRANS_INTRANS, but not the same object.)
      connection.new(:old, false, PG::PQTRANS_INTRANS), closing.new(:new, false, PG::PQTRANS_INTRANS.to_f)]
    Duel::PostgreSQL.settle(connections)

    assert_equal [[:old, :exec_params, "", []], [:new, :close_portal, ""]], sent
    assert_predicate Duel::PostgreSQL::NO_PARAMS, :frozen?
  end

  private

  # Runs the block with Duel's EXE +exe+ (as Windows's is, say), which
  # Duel.find_program adds to a program's name.
  def exe(exe)
    saved = Duel::Platform::EXE
    Duel::Platform.send(:remove_const, :EXE)
    Duel::Platform.const_set(:EXE, exe)
    yield
  ensure
    Duel::Platform.send(:remove_const, :EXE)
    Duel::Platform.const_set(:EXE, saved)
  end

  # A directory with an icacls that writes its arguments to a file, and
  # that file's path.
  def fake_icacls
    bin = File.join(@dir, "fake")
    args = File.join(@dir, "icacls.args")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "icacls"), "#!/bin/sh\necho \"$*\" > #{args}\n")
    File.chmod(0o755, File.join(bin, "icacls"))
    [bin, args]
  end

  # Yields a block that measures, with +config+, 20 iterations of a
  # query (of 2 rows, sent with the extended protocol) inside an
  # around_iteration hook's transaction, on the server of +env+, while
  # another connection is closed, and another in a failed transaction.
  def in_a_transaction(env)
    pg, closed, failed = Array.new(3) { PG.connect(env.fetch(Duel::PostgreSQL::URL)) }
    pg.exec("CREATE TABLE items (id int); INSERT INTO items VALUES (1), (2)")
    closed.close
    failed.exec("BEGIN")
    assert_raises(PG::DivisionByZero) { failed.exec("SELECT 1 / 0") }
    around = lambda do |iteration|
      pg.exec("BEGIN; SAVEPOINT duel")
      iteration.call
      pg.exec("ROLLBACK")
    end
    yield ->(config) { Duel::Testing.measure(config, n: 20, around_iteration: around) { pg.exec_params("SELECT id FROM items WHERE id > $1", [0]) } }
  ensure
    [pg, failed].each { |c| c&.close }
  end

  # pg_stat_statements' rows, by query id: calls, rows, blocks, time (ms).
  BIG = 2**70
  ROWS = {"1" => [1, 2, 3, 0.5], "2" => [1, 1, 1, 0.25], "3" => [1, 1, 1, 0.25], "4" => [1, 1, 1, 0.25], "5" => [BIG, 0, 0, 0.0]}.freeze

  # Reads Statements (#read) over a server whose pg_stat_statements has
  # these +rows+, as they are at each reading.
  def reader(rows)
    statements = Duel::PostgreSQL::Statements.new(Data.define(:value).new(:connection))
    columns = ->(_connection) { [rows.keys, *(0..3).map { |i| rows.values.map { |numbers| numbers.fetch(i) } }] }
    -> { replacing(Duel::PostgreSQL, :columns, columns) { statements.read } }
  end

  # A reading (Snapshot::Reading) of these statements' +numbers+, read
  # after +previous+ (by default, a reading of none), which says these
  # +changed+.
  def reading(numbers, previous = {}, changed = [])
    Data.define(:context).new(Duel::PostgreSQL::Statements::Reading.new(numbers, previous, changed))
  end

  # What postgres shows for +sql+, run in single-user mode in the
  # database "duel" of the cluster in +data+ (no server started).
  def single_user(data, sql)
    IO.popen([File.join(POSTGRES, "postgres"), "--single", "-D", data, "duel"], "r+", err: %i[child out]) do |io|
      io.puts(sql)
      io.close_write
      io.read
    end
  end

  # The rows a query returns, on a connection to the worker's server
  # (libpq's environment).
  def query(sql)
    pg = PG.connect
    pg.exec(sql).values
  ensure
    pg&.close
  end
end
