# frozen_string_literal: true

require_relative "test_helper"

class DuelModuleTest < DuelTest
  cover "Duel.config"
  cover "Duel.configure"
  cover "Duel.load_config"
  cover "Duel.benchmarks"
  cover "Duel.record"
  cover "Duel.records"
  cover "Duel.mode"
  cover "Duel.side"
  cover "Duel.unix_sockets?"
  cover "Duel.windows?"
  cover "Duel.path?"
  cover "Duel.find_program"

  # What a plugin rescues is there with Duel alone, before a run loads
  # the runner.
  def test_failed_with_duel_alone
    said, status = Duel::Spawn.open3(:capture2e, *RUBY_COMMAND, "-I", File.expand_path("../lib", __dir__), "-e",
      %(require "duel"; print Duel::Failed.superclass, " ", defined?(Duel::Runner).inspect))

    assert_equal ["Duel::Error nil", true], [said.lines.last, status.success?]
  end

  # What's recorded under a key is one Hash, made the first time, and
  # every key's is the workers' to send the runner.
  def test_records
    assert_equal({}, Duel.records)
    checks = Duel.record("checks")
    checks["a"] = {"skipped" => "no"}

    assert_same checks, Duel.record("checks")
    assert_equal({"checks" => {"a" => {"skipped" => "no"}}}, Duel.records)
    Duel.records.delete("checks")
    Duel.remove_instance_variable(:@records)

    assert_equal({}, Duel.records)
  end

  # A worker's kind of run, and its side, are what its environment
  # says: by default, `duel`'s, and no side (outside a worker).
  def test_mode_and_side
    assert_equal [:duel, nil], [Duel.mode, Duel.side]
    with_env(Duel::MODE => "rank", Duel::SIDE => "base") { assert_equal [:rank, "base"], [Duel.mode, Duel.side] }
    assert_equal %w[DUEL_MODE DUEL_SIDE], [Duel::MODE, Duel::SIDE]
  end

  def test_version
    assert_match(/\A\d+\.\d+\.\d+\z/, Duel::VERSION)
  end

  def test_config_defaults_and_configure
    Duel.config = nil

    assert_equal Dir.pwd, Duel.config.root
    Duel.configure { |c| c.build = "make" }

    assert_equal "make", Duel.config.build
  end

  def test_load_config_roots_it_where_the_file_is
    path = File.join(tmpdir, "project", ".duel.rb")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, 'Duel.configure { |c| c.benchmarks = "perf/*.rb" }')
    config = Duel.load_config(path)

    assert_same config, Duel.config
    assert_equal File.join(tmpdir, "project"), config.root
    assert_equal "perf/*.rb", config.benchmarks
  end

  def test_load_config_from_a_relative_path
    FileUtils.mkdir_p(File.join(tmpdir, "lib"))
    File.write(File.join(tmpdir, "lib", ".duel.rb"), 'Duel.configure { |c| c.benchmarks = "wrong/*.rb" }')
    File.write(File.join(tmpdir, ".duel.rb"), 'Duel.configure { |c| c.benchmarks = "right/*.rb" }')
    $LOAD_PATH.unshift(File.join(tmpdir, "lib"))
    config = Dir.chdir(tmpdir) { Duel.load_config(".duel.rb") }

    assert_equal [File.realpath(tmpdir), "right/*.rb"], [File.realpath(config.root), config.benchmarks]
    assert_equal config.root, File.expand_path(config.root), "absolute"
  ensure
    $LOAD_PATH.delete(File.join(tmpdir, "lib"))
  end

  # A plugin's server on a Unix socket, but on Windows, or where there
  # are none.
  def test_unix_sockets_but_on_windows_or_where_there_are_none
    assert_equal !Duel::Platform::WINDOWS && Duel::Control::UNIX, Duel.unix_sockets?
    with_constants(Duel::Control, UNIX: true) do
      assert stub(Duel, :windows?, -> { false }) { Duel.unix_sockets? }
      refute stub(Duel, :windows?, -> { true }) { Duel.unix_sockets? }, "where Duel.windows? says it's Windows"
    end
    refute with_constants(Duel::Control, UNIX: false) { stub(Duel, :windows?, -> { false }) { Duel.unix_sockets? } }, "where Ruby has none"
  end

  # A plugin's server by a path, with a / or a \ in it (Windows's), or
  # by a name, on the PATH.
  def test_a_program_by_a_path_or_a_name
    assert_equal [true, true, true, false], ["bin/mysqld", "/usr/sbin/mysqld", "C:\\mysql\\bin\\mysqld", "mysqld"].map { |program| Duel.path?(program) }
  end

  # A plugin's server program by name: in the first of the PATH's
  # directories that has it, as it is or ending with EXE (mysqld.exe, on
  # Windows), and a file, not a directory. (Files ending in .bat, which
  # Windows runs, and others can once they may.)
  def test_finding_a_program_by_name
    first, second, _, find = programs

    assert_equal File.join(first, "server.bat"), find.call("server.bat"), "the first directory's that has it"
    assert_equal File.join(second, "other.bat"), find.call("other.bat")
    assert_equal File.join(first, "both.bat"), find.call("both.bat"), "as it is, before with EXE"
    assert_equal File.join(second, "exe.bat.exe"), find.call("exe.bat"), "or with EXE"
    assert_nil find.call("exe.bat", exe: ".cmd")
    assert_nil find.call("dir.bat"), "a directory"
    assert_nil find.call("none.bat")
    assert_nil find.call("server.bat", ""), "no PATH, no directories"
  end

  # A plugin's server program by a path: as it is (expanded), or ending
  # with EXE, and not the PATH's. And by default, the PATH's, with
  # Platform::EXE.
  def test_finding_a_program_by_a_path
    first, second, empty, find = programs
    # (The PATH as ENV.fetch reads it, not the process's own: on JRuby on
    # Windows, a PATH taken away and given back leaves processes that the
    # tests start after it without one.)
    fetch = ENV.method(:fetch)
    path = ->(value) { ->(name, *default, &block) { (name == "PATH") ? (value || default.fetch(0)) : fetch.call(name, *default, &block) } }

    assert_equal File.join(second, "both.bat.exe"), find.call(File.join(second, "both.bat")), "a path, with EXE"
    assert_equal File.join(second, "server.bat"), find.call(File.join(second, "server.bat"), first), "a path, not the PATH's"
    assert_nil find.call(File.join(empty, "server.bat")), "a path that isn't there"
    with_env("HOME" => tmpdir) { assert_equal File.join(File.expand_path(first), "server.bat"), find.call("~/first/server.bat"), "expanded" }
    stub(ENV, :fetch, path.call(second)) { assert_equal File.join(second, "server.bat"), Duel.find_program("server.bat", exe: ""), "the PATH's, by default" }
    stub(ENV, :fetch, path.call(nil)) { assert_nil Duel.find_program("server.bat", exe: ""), "no PATH" }
    with_constants(Duel::Platform, EXE: ".exe") do
      assert_equal File.join(second, "exe.bat.exe"), Duel.find_program("exe.bat", [empty, first, second].join(File::PATH_SEPARATOR)), "Platform::EXE, by default"
    end
    assert_equal RbConfig::CONFIG["EXEEXT"], Duel::Platform::EXE
  end

  # Not a file it can't run.
  def test_finding_no_program_it_cant_run
    skip "JRuby's File.executable? is true of every file on Windows" if Duel::Platform::JRUBY_ON_WINDOWS
    first, _, _, find = programs
    FileUtils.touch(File.join(first, "plain.txt"))

    assert_nil find.call("plain.txt")
  end

  # Whether it's Windows, for a plugin.
  def test_windows
    assert_equal Duel::Platform::WINDOWS, Duel.windows?
    assert with_constants(Duel::Platform, WINDOWS: true) { Duel.windows? }
    refute with_constants(Duel::Platform, WINDOWS: false) { Duel.windows? }
  end

  private

  # Directories of programs (first, second, and an empty one), and a
  # finder of a program in them, in that order (or in +path+), with
  # +exe+.
  def programs
    first, second, empty = %w[first second empty].map { |name| FileUtils.mkdir_p(File.join(tmpdir, name)).first }
    {first => %w[server.bat both.bat], second => %w[server.bat other.bat both.bat.exe exe.bat.exe]}.each do |dir, names|
      names.each { |name| FileUtils.touch(File.join(dir, name)) and FileUtils.chmod(0o755, File.join(dir, name)) }
    end
    FileUtils.mkdir_p(File.join(first, "dir.bat"))
    FileUtils.chmod(0o755, File.join(first, "dir.bat"))
    path = [empty, first, second].join(File::PATH_SEPARATOR)
    [first, second, empty, ->(program, path_ = path, exe: ".exe") { Duel.find_program(program, path_, exe:) }]
  end
end

class ConfigTest < DuelTest
  cover "Duel::Config*"
  cover "Duel.plugin"
  cover "Duel.plugins"

  def test_defaults
    assert_equal Dir.pwd, Duel::Config.new.root
    config = Duel::Config.new("/project")

    assert_equal "/project", config.root
    assert_equal "duel/**/*_duel.rb", config.benchmarks
    assert_equal "duel/**/*_rank.rb", config.ranks
    assert_equal %w[lib ext], config.watch
    assert_nil config.build, "no ext/"
    assert_nil config.main_branch, "origin/HEAD's"
    assert_nil config.library, "no gemspec"
    assert_equal "v*", config.release_tags
    assert_equal({version: [], worker: []}, config.prepares)
    assert_equal Duel::HOOKS.to_h { |hook| [hook, []] }, config.hooks
    assert_empty config.in_workers
    assert_empty config.plugins
    assert_empty config.metrics
  end

  # What Duel keeps for a project is in its tmp/duel, and what its
  # resources build once, in tmp/duel/cache.
  def test_state
    assert_equal "/project/tmp/duel", Duel::Config.new("/project").state
    assert_equal "/project/tmp/duel/cache", Duel::Config.new("/project").cache
  end

  def test_load_into_puts_lib_first_by_default
    config = Duel::Config.new(tmpdir)
    # (No gemspec: nothing to require.)
    assert_equal [tmpdir, nil], [config.root, config.library]
    config.load_into("/version")

    assert_equal "/version/lib", $LOAD_PATH.first
  ensure
    $LOAD_PATH.delete("/version/lib")
  end

  # A worker's copies of its version's native extensions go before its
  # lib/, so each is loaded from its copy, and before what a lambda for
  # the library does.
  def test_load_into_puts_the_copies_first
    config = Duel::Config.new(tmpdir)
    config.load_into("/version", copies: "/copies")

    assert_equal %w[/copies /version/lib], $LOAD_PATH.first(2)
    config.library = ->(_) { $LOAD_PATH.first }

    assert_equal "/other-copies", config.load_into("/other", copies: "/other-copies")
    refute_includes $LOAD_PATH, "/other/lib"
  ensure
    %w[/copies /version/lib /other-copies].each { |dir| $LOAD_PATH.delete(dir) }
  end

  # A lambda for the library loads each version, from its root, instead.
  def test_a_library_that_loads_the_version
    config = Duel::Config.new(tmpdir)
    loaded = []
    config.library = ->(root) { loaded << root }
    config.load_into("/version")
    config.library = Class.new(Proc).new { |root| loaded << [:a_kind_of_proc, root] }
    config.load_into("/other")

    assert_equal ["/version", [:a_kind_of_proc, "/other"]], loaded
    refute_includes $LOAD_PATH, "/version/lib"
  end

  def test_prepare_blocks_and_metrics
    config = Duel::Config.new
    worker = proc { 2 }
    version = proc { 3 }
    config.prepare(:worker, &worker)
    config.prepare(:version, &version)
    config.metric(Duel::Metric)

    assert_equal({version: [version], worker: [worker]}, config.prepares)
    assert_equal [Duel::Metric], config.metrics
    error = assert_raises(ArgumentError) { config.prepare(:run) { {} } }

    assert_equal "prepare(:version) or prepare(:worker), not prepare(:run)", error.message
    error = assert_raises(ArgumentError) { config.prepare(:worker) }

    assert_equal "prepare(:worker): give a block", error.message
    assert_equal({version: [version], worker: [worker]}, config.prepares, "nothing added")
  end

  # When the workflow comments on a pull request: on failures unless set,
  # and only when set to a mode there is.
  def test_comment
    config = Duel::Config.new

    assert_equal :failures, config.comment
    config.comment = :results

    assert_equal :results, config.comment
    error = assert_raises(Duel::Error) { config.comment = "never" }

    assert_equal 'c.comment = "never": give :always, :results, :changes, :failures, :improvements, :never', error.message
    assert_equal :results, config.comment, "unchanged"
    assert_equal %i[always results changes failures improvements never], Duel::Config::COMMENTS
    assert_predicate Duel::Config::COMMENTS, :frozen?
  end

  # A run's settings that .duel.rb can set too (as their options do):
  # each nil unless set, a number set as a Float (but jobs and processes,
  # whole numbers), and nil again for Duel's own. One that isn't a number,
  # or is out of range, fails.
  def test_run_settings
    config = Duel::Config.new
    names = %i[limit confidence jobs processes timeout time_limit warm]

    assert_equal names, Duel::Config::RUN_SETTINGS.keys
    assert_predicate Duel::Config::RUN_SETTINGS, :frozen?
    assert_equal [nil] * 7 + [{}], [*names.map { |name| config.public_send(name) }, config.run_settings]
    config.limit = 1
    config.confidence = 0.995
    config.jobs = 2
    config.processes = 6
    config.timeout = 30
    config.time_limit = 0.5
    config.warm = 0

    assert_equal({limit: 1.0, confidence: 0.995, jobs: 2, processes: 6, timeout: 30.0, time_limit: 0.5, warm: 0.0}, config.run_settings)
    assert_kind_of Float, config.timeout
    assert_kind_of Integer, config.processes
    assert_kind_of Integer, config.jobs
    config.warm = nil

    assert_equal({limit: 1.0, confidence: 0.995, jobs: 2, processes: 6, timeout: 30.0, time_limit: 0.5}, config.run_settings, "nil: Duel's own")
    {limit: [[0.99], "a ratio of 1 or more"], confidence: [[0, 1, 1.5], "a level above 0 and below 1"],
     jobs: [[0, 1.5], "a whole number, 1 or more"], processes: [[0, 2.5], "a whole number, 1 or more"], timeout: [[0], "seconds, more than 0"],
     time_limit: [[-1], "seconds, more than 0"], warm: [[-0.5], "seconds, 0 or more"]}.each do |name, (bads, what)|
      [*bads, "5"].each do |value|
        error = assert_raises(Duel::Error) { config.public_send(:"#{name}=", value) }

        assert_equal "c.#{name} = #{value.inspect}: give #{what}, or nil", error.message
        assert_equal what, Duel::Config.problem(name, value)
      end
    end

    assert_nil Duel::Config.problem(:confidence, 0.5)
    assert_equal({limit: 1.0, confidence: 0.995, jobs: 2, processes: 6, timeout: 30.0, time_limit: 0.5}, config.run_settings, "unchanged")
  end

  # Which runs a regression fails: every run unless set, and only when
  # set to runs there are.
  def test_fail_on
    config = Duel::Config.new

    assert_equal :every_run, config.fail_on
    config.fail_on = :pull_requests

    assert_equal :pull_requests, config.fail_on
    error = assert_raises(Duel::Error) { config.fail_on = "every_run" }

    assert_equal 'c.fail_on = "every_run": give :every_run, :pull_requests', error.message
    assert_equal :pull_requests, config.fail_on, "unchanged"
    assert_equal %i[every_run pull_requests], Duel::Config::FAIL_ON
    assert_predicate Duel::Config::FAIL_ON, :frozen?
  end

  # The settings that take a glob, a path, a name or a lambda take only
  # those (a list of the first two too, but an empty list of globs, which
  # would match every release tag), so a typo fails as it's set, saying
  # what to give, not deep in a run.
  def test_settings_that_take_one_or_a_list
    config = Duel::Config.new
    loads = ->(root) { root }
    kind_of_proc = Class.new(Proc).new { |root| root }
    {benchmarks: ["perf/*_duel.rb", %w[a/*.rb b/*.rb]], ranks: ["perf/*_rank.rb", %w[a/*.rb b/*.rb]], watch: ["app", %w[app lib], []], release_tags: ["v*", %w[v* my_gem-v*]],
     library: ["my_gem", loads, kind_of_proc, nil], build: ["make", nil], main_branch: ["origin/trunk", nil],
     ruby: ["/opt/ruby/bin/ruby", :version_file, loads, kind_of_proc, nil]}.each do |name, values|
      values.each do |value|
        config.public_send(:"#{name}=", value)
        set = config.public_send(name)

        value.nil? ? assert_nil(set, "#{name} = nil") : assert_same(value, set, "#{name} = #{value.inspect}")
      end
    end
    {benchmarks: [[42, "a glob, or a list of them"], [[], "a glob, or a list of them"], [["a", :b], "a glob, or a list of them"]],
     ranks: [[42, "a glob, or a list of them"], [[], "a glob, or a list of them"]],
     watch: [[:lib, "a path, or a list of them"], [[1], "a path, or a list of them"]],
     release_tags: [[[], "a glob, or a list of them"], [/v/, "a glob, or a list of them"]],
     library: [[:my_gem, "a library's name, a lambda (->(root) { ... }), or nil"]],
     build: [[%w[make], "a shell command, or nil"]], main_branch: [[:main, "a branch (origin/main, say), or nil"]],
     ruby: [[:version, "a Ruby's path, :version_file, a lambda (->(root) { ... }), or nil"]]}.each do |name, wrongs|
      wrongs.each do |value, give|
        error = assert_raises(Duel::Error) { config.public_send(:"#{name}=", value) }

        assert_equal "c.#{name} = #{value.inspect}: give #{give}", error.message
      end
    end
  end

  # The label that accepts a regression: "duel: accept" unless set, nil
  # for none, and only a name.
  def test_accept_label
    config = Duel::Config.new

    assert_equal "duel: accept", config.accept_label
    config.accept_label = nil

    assert_nil config.accept_label
    config.accept_label = "perf: accept"

    assert_equal "perf: accept", config.accept_label
    error = assert_raises(Duel::Error) { config.accept_label = :accept }

    assert_equal "c.accept_label = :accept: give a label's name, or nil", error.message
    assert_equal "perf: accept", config.accept_label, "unchanged"
    config.accept_label = nil

    assert_nil config.accept_label
  end

  # What a push is compared with: the commit before it unless set, and
  # only when set to a baseline there is.
  def test_push_base
    config = Duel::Config.new

    assert_equal :before, config.push_base
    config.push_base = :last_passed

    assert_equal :last_passed, config.push_base
    error = assert_raises(Duel::Error) { config.push_base = "before" }

    assert_equal 'c.push_base = "before": give :before, :last_passed', error.message
    assert_equal :last_passed, config.push_base, "unchanged"
    assert_equal %i[before last_passed], Duel::Config::PUSH_BASES
    assert_predicate Duel::Config::PUSH_BASES, :frozen?
  end

  # Each version's Ruby: the runner's unless set.
  def test_ruby
    config = Duel::Config.new

    assert_nil config.ruby
    config.ruby = :version_file

    assert_equal :version_file, config.ruby
  end

  # Blocks for workers, and measures' settings changed by name.
  def test_in_worker_blocks_and_measures
    config = Duel::Config.new
    made = config.in_worker { |w| w }
    config.measure("cpu", limit: 1.05)
    config.measure("cpu", floor: 5)
    config.measure("rows", skip: true)

    assert_instance_of Duel::InWorker, made
    assert_equal 1, config.in_workers.size
    assert_equal({"cpu" => {limit: 1.05, floor: 5}, "rows" => {skip: true}}, config.measures)
    assert_equal [true, false, false], %w[rows cpu pages].map { |name| config.skip?(name) }
    config.measure("rows", skip: false)

    refute config.skip?("rows")
    assert_equal %w[cpu rows], config.measures.keys, "nothing added by asking"
  end

  # What an in_worker block returns, in the worker it ran in (its Stops),
  # forgotten when the worker ends, after what the block gave at_stop.
  def test_in_worker_values
    config = Duel::Config.new
    log = []
    made = config.in_worker do |w|
      w.at_stop { log << [:closed, made.value] }
      :connection
    end
    error = assert_raises(Duel::Error) { made.value }

    assert_equal "made in each worker only (c.in_worker): in tests, inside Duel::Testing.in_worker", error.message
    stops = Duel::Stops.new
    config.in_workers.each { |block| block.call(stops) }

    assert_equal :connection, made.value
    assert_raises(Duel::Error) { stops.run }
    assert_empty log, "forgotten first"
    nothing = config.in_worker { |_| nil }
    config.in_workers.last.call(Duel::Stops.new)

    assert_nil nothing.value, "nil, made"
  end

  # The hooks, in the order they were given, by name: a hook is a block,
  # and around_iteration's takes the iteration.
  def test_hooks
    config = Duel::Config.new
    hooks = Duel::HOOKS.to_h { |hook| [hook, (hook == :around_iteration) ? proc { |_iteration| hook } : proc { hook }] }
    hooks.each { |hook, block| config.public_send(hook, &block) }
    config.setup(&hooks.fetch(:setup))

    assert_equal hooks.transform_values { |block| [block] }.merge(setup: [hooks.fetch(:setup)] * 2), config.hooks
    error = assert_raises(ArgumentError) { config.after_iterations }

    assert_equal "after_iterations: give a block (or a lambda), not nil", error.message
    error = assert_raises(ArgumentError) { config.around_iteration { nil } }

    assert_equal "around_iteration: take the iteration, and run it: { |iteration| ... iteration.call ... }", error.message
    assert_raises(ArgumentError) { config.around_iteration { |iteration, _more| iteration.call } }
    assert_equal 1, config.hooks.fetch(:around_iteration).size, "nothing added"
  end

  # A plugin, by name: required (duel/<name>), and configured with its
  # options, once (using it again returns what that did), and listed,
  # and what it says each worker's resources take (if it says) counted.
  # Its DSL module's methods (its own, not one it includes) are the
  # DSL's from then on, however many configurations use it.
  def test_use
    config = Duel::Config.new
    lib = tmpdir
    FileUtils.mkdir_p(File.join(lib, "duel"))
    File.write(File.join(lib, "duel", "fake_cache.rb"), <<~RUBY)
      module FakeShared
        module DSL
          def duel_shared = nil
        end
      end

      module FakeCache
        include FakeShared

        def self.configure(config, size: 1, ttl: nil)
          config.measure("cpu", limit: size)
          [:installed, size, ttl, config.use(:fake_store)]
        end

        def self.worker_memory = 100
      end
      Duel.plugin(:fake_cache, FakeCache)
    RUBY
    File.write(File.join(lib, "duel", "fake_store.rb"), <<~RUBY)
      module FakeStore
        module DSL
          def duel_stored(name) = duel(name) { :stored }
        end

        def self.configure(config) = config.use(:fake_cache)
      end
      Duel.plugin(:fake_store, FakeStore)
    RUBY
    $LOAD_PATH.unshift(lib)

    refute Duel::DSL.method_defined?(:duel_stored)
    assert_equal [:installed, 2, nil, nil], config.use(:fake_cache, size: 2)
    assert_equal({"cpu" => {limit: 2}}, config.measures)
    assert_equal %i[fake_cache fake_store], config.plugins, "in the order first used"
    DSL.duel_stored("stored")

    assert_equal :stored, Duel.benchmarks.fetch("stored").body.call
    refute Duel::DSL.method_defined?(:duel_shared)
    Duel::Config.new.use(:fake_store)

    assert_equal [:installed, 2, nil, nil], config.use(:fake_cache), "once"
    assert_equal [:installed, 2, nil, nil], config.use(:fake_cache, size: 2), "with the same options"
    assert_equal [100, 0], [config.worker_memory, Duel::Config.new.worker_memory], "what a plugin says each worker's resources take, once"
    error = assert_raises(Duel::Error) { config.use(:fake_cache, size: 3, ttl: 4) }

    assert_equal "c.use :fake_cache: used already, without size: 3, ttl: 4: give a plugin's options the first time it's used", error.message
    assert_raises(ArgumentError) { Duel::Config.new.use(:fake_cache, sise: 2) }
  ensure
    $LOAD_PATH.delete(lib)
    $LOADED_FEATURES.reject! { |feature| feature.start_with?(lib) }
    %i[FakeShared FakeCache FakeStore].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name, false) }
  end

  # The most workers whose resources run at once, as the plugins used
  # say: the fewest any says, and nil where none does (one that doesn't
  # say, or says nil).
  def test_the_plugins_worker_limit
    lib = tmpdir
    FileUtils.mkdir_p(File.join(lib, "duel"))
    {FakeRoomy: "20", FakeTight: "10", FakeRoomier: "30", FakeUnlimited: "nil", FakePlain: nil}.each do |name, limit|
      file = name.to_s.gsub(/(?<!\A)([A-Z])/, "_\\1").downcase
      File.write(File.join(lib, "duel", "#{file}.rb"), <<~RUBY)
        module #{name}
          def self.configure(config) = nil
          #{"def self.worker_limit = #{limit}" if limit}
        end
        Duel.plugin(:#{file}, #{name})
      RUBY
    end
    $LOAD_PATH.unshift(lib)
    config = Duel::Config.new

    assert_nil config.worker_limit, "no plugins"
    config.use(:fake_plain)
    config.use(:fake_unlimited)

    assert_nil config.worker_limit, "none says"
    config.use(:fake_roomy)

    assert_equal 20, config.worker_limit
    config.use(:fake_tight)

    assert_equal 10, config.worker_limit, "the fewest"
    config.use(:fake_roomier)

    assert_equal 10, config.worker_limit, "the fewest, not the last"
  ensure
    $LOAD_PATH.delete(lib)
    $LOADED_FEATURES.reject! { |feature| feature.start_with?(lib) }
    %i[FakeRoomy FakeTight FakeRoomier FakeUnlimited FakePlain].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name, false) }
  end

  # A plugin that isn't there, or doesn't register itself, fails, saying
  # so, and one whose own requires fail fails as they do.
  def test_use_fails
    lib = tmpdir
    FileUtils.mkdir_p(File.join(lib, "duel"))
    File.write(File.join(lib, "duel", "fake_nothing.rb"), "")
    File.write(File.join(lib, "duel", "fake_broken.rb"), "require \"no_such_library_anywhere\"\n")
    $LOAD_PATH.unshift(lib)
    error = assert_raises(Duel::Error) { Duel::Config.new.use(:fake_missing) }

    assert_equal "c.use :fake_missing: no duel/fake_missing to require: add the duel-fake_missing gem to the Gemfile", error.message
    error = assert_raises(Duel::Error) { Duel::Config.new.use(:fake_nothing) }

    assert_equal "c.use :fake_nothing: duel/fake_nothing registers no plugin :fake_nothing (Duel.plugin)", error.message
    error = assert_raises(LoadError) { Duel::Config.new.use(:fake_broken) }

    assert_equal "no_such_library_anywhere", error.path
    assert_equal :fake, Duel.plugin(:fake, Duel)
    assert_same Duel, Duel.plugins.fetch(:fake)
  ensure
    $LOAD_PATH.delete(lib)
    $LOADED_FEATURES.reject! { |feature| feature.start_with?(lib) }
  end

  # Running totals, one by name (with its settings) or several.
  def test_metrics_of_running_totals
    config = Duel::Config.new
    config.metric("queries") { 1 }
    config.metric("wait", kind: :timed, floor: 5) { 2 }
    config.metric("a" => {kind: :timed}, "b" => {}) { {"a" => 3, "b" => 4} }
    one, timed, several = config.metrics

    assert_equal [Duel::Snapshot] * 3, config.metrics.map(&:superclass)
    assert_equal({"queries" => {}}, one.measures)
    assert_equal({"wait" => {kind: :timed, floor: 5}}, timed.measures)
    assert_equal({"a" => {kind: :timed}, "b" => {}}, several.measures)
    assert_equal [{"queries" => 1}, {"wait" => 2}, {"a" => 3, "b" => 4}], config.metrics.map { |metric| metric.read.totals }
    config.metric({"c" => {}}) { 5 }

    assert_equal({"c" => {}}, config.metrics.last.measures)
    said = ->(*) { "said" }
    config.metric("d") { 6 }.details(&said)
    config.metric("e" => {}) { {"e" => 7} }.details(&said)

    assert_equal [said, said], config.metrics.last(2).map(&:explainer), "and what explains them"
    assert_same Duel::Metrics::CPU, config.metric(Duel::Metrics::CPU), "a class, as it is"
    assert_raises(Duel::Error) { config.metric("f", toleranse: 1) { 8 } }
    error = assert_raises(Duel::Error) { config.measure("cpu", limt: 1.1) }

    assert_match(/\Acpu: no setting limt/, error.message)
  end

  def test_benchmark_files_are_sorted_from_the_root
    root = project(tmpdir, benchmarks: "")
    File.write(File.join(root, "duel", "a_duel.rb"), "")
    FileUtils.mkdir_p(File.join(root, "duel", "sub"))
    File.write(File.join(root, "duel", "sub", "b_duel.rb"), "")
    File.write(File.join(root, "duel", "duel_helper.rb"), "")

    assert_equal %w[duel/a_duel.rb duel/sample_duel.rb duel/sub/b_duel.rb].map { |f| File.join(root, f) },
      Duel::Config.new(root).files_of(:duel), "files named *_duel.rb"
    config = Duel::Config.new(root)
    config.benchmarks = %w[duel/sub/*_duel.rb duel/**/*_duel.rb]

    assert_equal %w[duel/sub/b_duel.rb duel/a_duel.rb duel/sample_duel.rb].map { |f| File.join(root, f) }, config.files_of(:duel),
      "a list's, in its order, each once"
    assert_equal %w[duel/sub/*_duel.rb duel/**/*_duel.rb], [config.benchmarks, config.files(:duel)].uniq.first
  end

  # A file of ranks: one that calls duel_rank.
  RANK = %(duel_rank("parse", order: %i[a b]) { |entry| entry }\n)

  # The ranks' files are their own: named *_rank.rb, or as c.ranks says.
  def test_rank_files
    root = project(tmpdir, benchmarks: "")
    File.write(File.join(root, "duel", "parse_rank.rb"), RANK)
    File.write(File.join(root, "duel", "a_rank.rb"), RANK)
    config = Duel::Config.new(root)

    assert_equal %w[duel/a_rank.rb duel/parse_rank.rb].map { |f| File.join(root, f) }, config.files_of(:rank)
    assert_equal [File.join(root, "duel", "sample_duel.rb")], config.files_of(:duel)
    config.ranks = %w[duel/parse_rank.rb duel/*_rank.rb]

    assert_equal %w[duel/parse_rank.rb duel/a_rank.rb].map { |f| File.join(root, f) }, config.files_of(:rank)
    assert_equal %w[duel/parse_rank.rb duel/*_rank.rb], config.files(:rank)
    config.benchmarks = "duel/**/*.rb"

    assert_equal [File.join(root, "duel", "sample_duel.rb")], config.files_of(:duel), "a file both match is a file of ranks"
    config.benchmarks = %w[duel/**/*_duel.rb duel/a_rank.rb]
    error = assert_raises(Duel::Error) { config.files_of(:duel) }

    assert_equal "#{File.join(root, "duel", "a_rank.rb")} is a file of :duel and of :rank: give it one kind of run's files (c.files)", error.message,
      "a file of benchmarks named, with no wildcard, isn't left out without a word"
    config.benchmarks = "duel/**/*_duel.rb"
    config.ranks = "duel/**/*.rb"
    error = assert_raises(Duel::Error) { config.files_of(:rank) }

    assert_equal "#{File.join(root, "duel", "sample_duel.rb")} is a file of :duel and of :rank: give it one kind of run's files (c.files)",
      error.message, "a glob of ranks broader than the benchmarks' doesn't take them from duel without a word"
    config.benchmarks = %w[duel/**/*.rb duel/*_duel.rb]

    assert_raises(Duel::Error, "nor where another of duel's is broader") { config.files_of(:duel) }
    config.benchmarks = "duel/**/*.rb"
    File.write(File.join(root, "duel", "sample_duel.rb"), %(duel("sample") { 1 }\n))
    error = assert_raises(Duel::Error) { config.files_of(:duel) }

    assert_equal "#{File.join(root, "duel", "sample_duel.rb")} is a file of :rank (c.ranks: duel/**/*.rb), but calls duel, " \
      "so `duel` would leave out its benchmarks: give c.ranks a glob that doesn't match it",
      error.message, "a glob no broader than the ranks' doesn't leave duel none without a word"
  end

  # A broad glob of benchmarks, with nothing but ranks beside them yet,
  # leaves them to duel rank: a project can add its ranks first.
  def test_ranks_before_any_benchmark
    root = project(tmpdir, benchmarks: nil)
    FileUtils.mkdir_p(File.join(root, "duel"))
    File.write(File.join(root, "duel", "a_rank.rb"), RANK)
    config = Duel::Config.new(root)
    config.benchmarks = "duel/**/*.rb"

    assert_empty config.files_of(:duel)
    assert_equal [File.join(root, "duel", "a_rank.rb")], config.files_of(:rank)
  end

  # A file that a glob of benchmarks leaves to the ranks, but that calls
  # duel, holds benchmarks: duel doesn't leave them out without a word.
  def test_a_file_of_ranks_with_no_rank
    root = project(tmpdir, benchmarks: "")
    File.write(File.join(root, "duel", "a_rank.rb"), RANK)
    File.write(File.join(root, "duel", "page_rank.rb"), %(duel("page rank") { 1 }\n))
    config = Duel::Config.new(root)

    assert_equal [File.join(root, "duel", "sample_duel.rb")], config.files_of(:duel), "a glob of benchmarks that doesn't match it"
    config.benchmarks = "duel/**/*.rb"
    error = assert_raises(Duel::Error) { config.files_of(:duel) }

    assert_equal "#{File.join(root, "duel", "page_rank.rb")} is a file of :rank (c.ranks: duel/**/*_rank.rb), but calls duel, " \
      "so `duel` would leave out its benchmarks: give c.ranks a glob that doesn't match it", error.message
    assert_raises(Duel::Error, "and duel rank says so too") { config.files_of(:rank) }
    config.ranks = "duel/a_rank.rb"

    assert_equal %w[duel/page_rank.rb duel/sample_duel.rb].map { |f| File.join(root, f) }, config.files_of(:duel)
    config.ranks = "duel/**/*_rank.rb"
    File.write(File.join(root, "duel", "page_rank.rb"), %(# unlike duel_rank, it's\nduel("page rank") { "duel_rank" }\n))
    error = assert_raises(Duel::Error, "a duel_rank in a comment or a string isn't a call") { config.files_of(:duel) }

    assert_match(/page_rank\.rb is a file of :rank /, error.message)
    File.write(File.join(root, "duel", "page_rank.rb"), %(# unlike duel, it's\nrank_pages("duel")\n))

    assert_equal [File.join(root, "duel", "sample_duel.rb")], config.files_of(:duel),
      "a file of ranks that defines them through a helper, with duel in a comment or a string, holds none of duel's"
  end

  # A file of ranks that defines duel's benchmarks another way than
  # duel (duel_process, or ⚔️) holds them too, but one that calls a
  # method of another object's named duel holds none.
  def test_a_file_of_ranks_with_benchmarks_of_other_kinds
    root = project(tmpdir, benchmarks: "")
    config = Duel::Config.new(root)
    config.benchmarks = "duel/**/*.rb"
    page = File.join(root, "duel", "page_rank.rb")
    {%(duel_process "boot", code: "1"\n) => "duel_process", %(⚔️("sword") { 1 }\n) => "⚔️", %(⚔ { 1 }\n) => "⚔", %(duel("x", "mode" => :check) { 1 }\n) => "duel",
     %(self.duel("page rank") { 1 }\n) => "duel", %(duel("page rank", mode: :duel) { 1 }\n) => "duel"}.each do |code, method|
      File.write(page, code)
      error = assert_raises(Duel::Error, code) { config.files_of(:duel) }

      assert_equal "#{page} is a file of :rank (c.ranks: duel/**/*_rank.rb), but calls #{method}, " \
        "so `duel` would leave out its benchmarks: give c.ranks a glob that doesn't match it", error.message
    end
    File.write(page, %(duel_rank("fight", order: %w[a b]) { |w| Arena.new.duel(w) }\nFencing.duel\n))

    assert_equal [File.join(root, "duel", "sample_duel.rb")], config.files_of(:duel), "a duel of another object's isn't the DSL's"
  end

  # Where Prism won't load (on JRuby on Windows), a file's text says what
  # it calls, as Prism would: the same files fail, and the same pass.
  def test_a_file_of_ranks_with_benchmarks_without_prism
    root = project(tmpdir, benchmarks: "")
    config = Duel::Config.new(root)
    config.benchmarks = "duel/**/*.rb"
    page = File.join(root, "duel", "page_rank.rb")
    stub(Duel::Config, :prism?, -> { false }) do
      {%(duel_process "boot", code: "1"\n) => "duel_process", %(⚔️("sword") { 1 }\n) => "⚔️", %(⚔ { 1 }\n) => "⚔",
       %(duel("x", "mode" => :check) { 1 }\n) => "duel", %(self.duel("page rank") { 1 }\n) => "duel",
       %(duel("page rank", mode: :duel) { 1 }\n) => "duel"}.each do |code, method|
        File.write(page, code)
        error = assert_raises(Duel::Error, code) { config.files_of(:duel) }

        assert_equal "#{page} is a file of :rank (c.ranks: duel/**/*_rank.rb), but calls #{method}, " \
          "so `duel` would leave out its benchmarks: give c.ranks a glob that doesn't match it", error.message
      end
      File.write(page, %(duel_rank("fight", order: %w[a b]) { |w| Arena.new.duel(w) }\nFencing.duel\n))

      assert_equal [File.join(root, "duel", "sample_duel.rb")], config.files_of(:duel), "a duel of another object's isn't the DSL's"
    end
  end

  # A file's text calls a DSL method of duel's where a line starts with
  # it, outside a =begin comment, with no options of a plugin's on that
  # line.
  def test_duel_call_in_text
    {"duel 'x' do\n" => :duel, "  duel('x') { 1 }\n" => :duel, "self.duel 'x'\n" => :duel, "duel\n" => :duel, "⚔️ 'x'\n" => :⚔️,
     "⚔('x')\n" => :⚔, "duel_process 'x', code: '1', mode: :check\n" => :duel_process, "duel 'x', mode: :duel\n" => :duel,
     "duel 'x', mode:  :duel\n" => :duel, "x = 1\nduel 'x'\n" => :duel, "=begin\n=end\nduel 'x'\n" => :duel,
     "# duel 'x'\n" => nil, "duel_rank 'x'\n" => nil, "duelist = 1\n" => nil, "duel? x\n" => nil, "duel! x\n" => nil,
     "game.duel 'x'\n" => nil, "x = duel 'x'\n" => nil, "duel 'x', mode: :check\n" => nil, "duel 'x', mode: :dueling\n" => nil,
     "duel 'x', mode: MODE\n" => nil, "duel 'x', **options\n" => nil, "=begin\nduel 'x'\n=end\n" => nil}.each do |text, call|
      found = Duel::Config.duel_call_in_text(text)

      call ? assert_equal(call, found, text) : assert_nil(found, text)
    end
  end

  # Whether Prism loads, asked once: where it won't, the answer is no.
  def test_prism_that_wont_load
    Duel::Config.instance_variable_set(:@prism, nil)
    required = []
    stub(Duel::Config, :require, ->(name) { (required << name) && raise(LoadError, "no libprism") }) do
      refute_predicate Duel::Config, :prism?
      refute_predicate Duel::Config, :prism?
    end

    assert_equal ["prism"], required, "asked once"
    Duel::Config.instance_variable_set(:@prism, nil)
    # (Not on JRuby on Windows.)
    loads = begin
      require "prism"
      true
    rescue LoadError
      false
    end

    assert_equal loads, Duel::Config.prism?
  ensure
    Duel::Config.instance_variable_set(:@prism, nil)
  end

  # A file that a glob of benchmarks leaves to a plugin's kind of run,
  # but that defines duel's benchmarks, fails as a file of ranks does: a
  # duel with the plugin's mode: (or a mode: Duel can't read, or options
  # splatted) is the plugin's.
  def test_a_file_of_a_plugins_kind_with_duels_benchmarks
    root = project(tmpdir, benchmarks: "")
    config = Duel::Config.new(root)
    config.benchmarks = "duel/**/*.rb"
    config.mode(:check, files: "duel/*_check.rb")
    check = File.join(root, "duel", "a_check.rb")
    File.write(check, %(duel("x", mode: :check) { 1 }\nduel("y", mode: MODE) { 1 }\nduel("z", **OPTIONS) { 1 }\n))

    assert_equal [File.join(root, "duel", "sample_duel.rb")], config.files_of(:duel)
    File.write(check, %(duel("x", mode: :check) { 1 }\nduel("y", judge: :counted) { 1 }\n))
    error = assert_raises(Duel::Error) { config.files_of(:duel) }

    assert_equal "#{check} is a file of :check (c.files(:check): duel/*_check.rb), but calls duel, " \
      "so `duel` would leave out its benchmarks: give c.files(:check) a glob that doesn't match it", error.message
  end

  # Globs of benchmarks in directories of their own are each broader than
  # the ranks' in theirs.
  def test_rank_files_in_directories_of_their_own
    root = project(tmpdir, benchmarks: "")
    FileUtils.mkdir_p(File.join(root, "perf"))
    File.write(File.join(root, "duel", "a_rank.rb"), RANK)
    File.write(File.join(root, "perf", "b_rank.rb"), RANK)
    File.write(File.join(root, "perf", "b_duel.rb"), "")
    config = Duel::Config.new(root)
    config.benchmarks = %w[duel/**/*.rb perf/**/*.rb]
    config.ranks = "{duel,perf}/**/*_rank.rb"

    assert_equal %w[duel/sample_duel.rb perf/b_duel.rb].map { |f| File.join(root, f) }, config.files_of(:duel)
    assert_equal %w[duel/a_rank.rb perf/b_rank.rb].map { |f| File.join(root, f) }, config.files_of(:rank)
    config.ranks = %w[{duel,perf}/**/*_rank.rb duel/other/*.rb]
    FileUtils.mkdir_p(File.join(root, "duel", "other"))
    File.write(File.join(root, "duel", "other", "c.rb"), RANK)

    assert_equal %w[duel/sample_duel.rb perf/b_duel.rb].map { |f| File.join(root, f) }, config.files_of(:duel), "duel's glob covers it"
    FileUtils.mkdir_p(File.join(root, "perf", "sub"))
    File.write(File.join(root, "perf", "sub", "d_rank.rb"), RANK)
    config.benchmarks = %w[duel/**/*.rb perf/*.rb]
    error = assert_raises(Duel::Error) { config.files_of(:duel) }

    assert_equal "#{File.join(root, "perf", "b_rank.rb")} is a file of :duel and of :rank: give it one kind of run's files (c.files)",
      error.message, "where the ranks' reach past duel's glob in its own directory"
  end

  # A plugin's kind of run has its own files, as it declares them, or as
  # .duel.rb sets them, before or after: `duel`'s are the rest, and a
  # file two others' match is a mistake.
  def test_a_plugins_kind_of_run
    root = project(tmpdir, benchmarks: "")
    File.write(File.join(root, "duel", "a_check.rb"), "")
    File.write(File.join(root, "duel", "b_rank.rb"), RANK)
    config = Duel::Config.new(root)

    assert_equal :check, config.mode(:check, files: "duel/*_check.rb")
    assert_equal [File.join(root, "duel", "a_check.rb")], config.files_of(:check)
    config.benchmarks = "duel/*.rb"

    assert_equal [File.join(root, "duel", "sample_duel.rb")], config.files_of(:duel), "the rest"
    assert_equal "duel/x_check.rb", config.files(:check, "duel/x_check.rb")
    config.mode(:check, files: "duel/*_check.rb")

    assert_equal "duel/x_check.rb", config.files(:check), ".duel.rb's, set first"
    assert_empty config.files_of(:check)
    config.files(:check, "duel/*.rb")
    error = assert_raises(Duel::Error) { config.files_of(:duel) }

    assert_equal "#{File.join(root, "duel", "b_rank.rb")} is a file of :rank and of :check: give it one kind of run's files (c.files)", error.message
  end

  # A kind of run that's no kind, or files that are no globs, fail,
  # saying what to give.
  def test_a_kind_of_run_and_its_files_that_arent
    config = Duel::Config.new(tmpdir)
    config.mode(:check, files: "duel/*_check.rb")
    error = assert_raises(Duel::Error) { config.files(:nope) }

    assert_equal "c.files(:nope): no such kind of run (:duel, :rank, :check)", error.message
    assert_raises(Duel::Error) { config.files_of(:nope) }
    error = assert_raises(Duel::Error) { config.files(:check, 3) }

    assert_equal "c.files(:check) = 3: give a glob, or a list of them", error.message
    error = assert_raises(Duel::Error) { config.mode(:other, files: []) }

    assert_equal "c.mode(:other, files:) = []: give a glob, or a list of them", error.message
    ["check", :Check, :"9x", :"a-b"].each do |mode|
      error = assert_raises(Duel::Error, mode.inspect) { config.mode(mode, files: "x") }

      assert_equal "config.mode(#{mode.inspect}): give a Symbol of lowercase letters, digits and underscores", error.message
    end
    assert_equal :a9_b, config.mode(:a9_b, files: %w[x y])
    assert_equal %w[x y], config.files(:a9_b)
    {duel: "benchmarks", rank: "ranks"}.each do |mode, setting|
      error = assert_raises(Duel::Error, mode.inspect) { config.mode(mode, files: "checks/**/*.rb") }

      assert_equal "config.mode(#{mode.inspect}): is Duel's own kind of run, whose files .duel.rb sets (c.#{setting})", error.message
    end
    assert_equal ["duel/**/*_duel.rb", "duel/**/*_rank.rb"], [config.benchmarks, config.ranks], "a plugin's can't change them"
  end
end

class DSLTest < DuelTest
  cover "Duel::DSL*"
  cover "Duel::Definition*"
  cover "Duel.file_hooks"
  cover "Duel.file_hook"
  cover "Duel.hook"
  cover "Duel.defining"
  cover "Duel.defining_file"
  cover "Duel::DSL.add"
  cover "Duel::DSL.define"

  # The DSL, called from +file+ (as a file of benchmarks calls it).
  def in_file(file, code) = Object.new.extend(Duel::DSL).instance_eval(code, file)

  def test_duel_defines_one
    body = proc { 1 }
    definition = duel("one", &body)

    assert_equal Duel::Definition.new("one", %i[timed counted], __FILE__, body, {}, nil, {}), definition
    assert_same definition, Duel.benchmarks.fetch("one")
    assert_equal :thread, definition.cpu
  end

  # A plugin's DSL method defines a benchmark of its own kind of run,
  # in that kind's files, with what the kind of run knows of it.
  def test_duel_of_a_plugins_kind_of_run
    Duel.config.mode(:check, files: "duel/*_check.rb")
    body = proc { 1 }
    meta = {"check" => {"budget" => 0.5}}
    definition = with_env(Duel::MODE => "check") { duel("c", mode: :check, meta:, &body) }

    assert_equal Duel::Definition.new("c", %i[timed counted], __FILE__, body, {}, nil, meta), definition
    assert_equal meta, definition.to_h.fetch("meta")
    error = assert_raises(ArgumentError) { duel("d", mode: :check) { 1 } }

    assert_equal 'duel "d": goes in a file of `duel check` (c.files(:check): duel/*_check.rb), which `duel check` loads, ' \
      "and `duel` doesn't", error.message
    error = assert_raises(ArgumentError) { duel("e", meta: "x") { 1 } }

    assert_equal 'duel "e": meta: "x": give a Hash', error.message
    assert_equal %w[c], Duel.benchmarks.keys
  end

  # What a benchmark's judged on: a list, or one, in JUDGED's order,
  # each told by a predicate.
  def test_judge
    timings = duel("timings", judge: %i[peak_memory timed]) { 1 }
    counts = duel("counts", judge: :counted) { 1 }
    both = duel("both") { 1 }

    assert_equal [%i[timed peak_memory], true, false, true, :process],
      [timings.judge, timings.timed?, timings.counted?, timings.peak_memory?, timings.cpu]
    assert_equal [%i[counted], false, true, false, :thread], [counts.judge, counts.timed?, counts.counted?, counts.peak_memory?, counts.cpu]
    assert_equal [%i[timed counted], true, true, false, :thread], [both.judge, both.timed?, both.counted?, both.peak_memory?, both.cpu]
    assert_equal [%i[timed counted peak_memory], %i[timed counted]], [Duel::JUDGED, Duel::JUDGE]
    assert_equal 4, Duel::COUNTS_ONLY
  end

  # Its timings, its counts, or both, and its peak memory with its
  # timings (measured at their iterations): nothing else.
  def test_judge_takes_what_it_can_judge
    [:memory, [], :peak_memory, %i[counted peak_memory], %i[timed memory]].each do |judge|
      error = assert_raises(ArgumentError) { duel("x", judge:) { 1 } }

      assert_equal "duel \"x\": judge: #{judge.inspect}: give :timed, :counted, or both, and :peak_memory with :timed", error.message
    end
    refute Duel.benchmarks.key?("x")
  end

  def test_en_garde
    in_file("/duel/swords_duel.rb", <<~RUBY)
      ⚔️ "crossed swords" do
        1
      end
      ⚔("crossed swords, in text") { 2 }
    RUBY

    assert_equal ["crossed swords", "crossed swords, in text"], Duel.benchmarks.keys
  end

  def test_names_are_unique
    duel("one") { nil }
    error = assert_raises(ArgumentError) { duel("one") { nil } }

    assert_equal 'duplicate benchmark "one"', error.message
    error = assert_raises(ArgumentError) { DSL.duel_process("one", "true") }

    assert_equal 'duplicate benchmark "one"', error.message
  end

  # A benchmark of a whole process: a command, or Ruby code, from its
  # file.
  def test_duel_process_defines_one
    in_file("/duel/boot_duel.rb", <<~RUBY)
      duel_process "boot", "bin/rails", "runner", "1"
      duel_process "shell", "bin/rails runner 1"
      duel_process "require", code: %(require "my_gem"), runs: 5
    RUBY

    assert_equal [Duel::Definition.new("boot", Duel::PROCESS_JUDGE, "/duel/boot_duel.rb", nil, {},
      {"command" => %w[bin/rails runner 1], "code" => nil, "runs" => nil}),
      Duel::Definition.new("shell", Duel::PROCESS_JUDGE, "/duel/boot_duel.rb", nil, {}, {"command" => ["bin/rails runner 1"], "code" => nil, "runs" => nil}),
      Duel::Definition.new("require", Duel::PROCESS_JUDGE, "/duel/boot_duel.rb", nil, {}, {"command" => nil, "code" => %(require "my_gem"), "runs" => 5})],
      Duel.benchmarks.values
    assert_equal({"command" => nil, "code" => %(require "my_gem"), "runs" => 5}, Duel.benchmarks.fetch("require").to_h.fetch("process"))
    [["neither"], ["both", "true", {code: "1"}]].each do |name, *command|
      options = command.last.is_a?(Hash) ? command.pop : {}
      error = assert_raises(ArgumentError) { DSL.duel_process(name, *command, **options) }

      assert_equal %(duel_process "#{name}": give a command, or code:, not both), error.message
    end
    refute Duel.benchmarks.key?("neither")
    error = assert_raises(ArgumentError) { DSL.duel_process("renamed", ruby: %(require "my_gem")) }

    assert_equal %(duel_process "renamed": give the code to run as code:, not ruby: (the Ruby it runs on is c.ruby's)), error.message
  end

  # Its runs a sample: a number, 1 or more.
  def test_duel_process_runs
    DSL.duel_process("one", "true", runs: 1)

    [0, -1, 2.0, "3", false].each do |runs|
      error = assert_raises(ArgumentError) { DSL.duel_process("boot", "true", runs: runs) }

      assert_equal %(duel_process "boot": runs: is a number of processes a sample, 1 or more, not #{runs.inspect}), error.message
    end
    assert_equal ["one"], Duel.benchmarks.keys
  end

  # What runs a benchmark in a worker doesn't run a process: duel's
  # options fail, saying why.
  def test_duel_process_takes_none_of_duels_options
    error = assert_raises(ArgumentError) { DSL.duel_process("boot", "true", around_iteration: ->(iteration) { iteration.call }) }

    assert_equal 'duel_process "boot": around_iteration is duel\'s, for a benchmark run in a worker: a process benchmark runs no ' \
      "hooks, and is judged on its CPU time and peak memory alone", error.message
    error = assert_raises(ArgumentError) { DSL.duel_process("boot", code: "1", judge: :counted, around_iteration: -> {}) }

    assert_match(/: judge, around_iteration are duel's, /, error.message)
    assert_empty Duel.benchmarks
  end

  # As a worker of `duel rank`, on +side+'s side (see Duel.mode and
  # Duel.side).
  def ranking(side = "base", &) = with_env(Duel::MODE => "rank", Duel::SIDE => side, &)

  # A rank's pairs: each entry and every later one, named for them,
  # judged on their timings alone (but the thread's CPU time, as a
  # benchmark judged on its counts too is, unless cpu: says the
  # process's), each running its later entry on its base's side, or its
  # earlier, on its head's (see Duel.side).
  def test_duel_rank_defines_a_pair_of_each_entry_and_every_later_one
    body = proc { |entry| entry }
    hooks = {setup: -> {}}
    ranking { DSL.duel_rank("parse", order: [:ox, "libxml", 3], limit: 1.1, **hooks, &body) }
    rank = {"name" => "parse", "earlier" => "ox", "later" => "libxml", "limit" => 1.1, "cpu" => "thread", "cases" => nil}
    first = Duel.benchmarks.fetch("parse: ox before libxml")

    assert_equal ["parse: ox before libxml", "parse: ox before 3", "parse: libxml before 3"], Duel.benchmarks.keys
    assert_equal Duel::Definition.new("parse: ox before libxml", %i[timed], __FILE__, body, hooks, nil, {"rank" => rank}, "libxml", nil, :thread), first
    assert_equal [:thread, true, false, false], [first.cpu, first.timed?, first.counted?, first.peak_memory?]
    assert_equal({"name" => "parse: ox before libxml", "judge" => %w[timed], "process" => nil, "meta" => {"rank" => rank}}, first.to_h)
    assert_equal [3, "3", 1.1], Duel.benchmarks.fetch("parse: libxml before 3").then { |d| [d.entry, d.meta.fetch("rank").fetch("later"), d.meta.fetch("rank").fetch("limit")] }
    assert_equal({"parse" => {"order" => %w[ox libxml 3], "left_out" => {}}}, Duel.record("ranks"))
    {"head" => [:ox, :ox, "libxml"], "base" => ["libxml", 3, 3]}.each do |side, entries|
      [Duel.benchmarks, Duel.records].each(&:clear)
      ranking(side) { DSL.duel_rank("parse", order: [:ox, "libxml", 3], &body) }

      assert_equal entries, Duel.benchmarks.values.map(&:entry), side
      assert_nil Duel.benchmarks.values.first.meta.fetch("rank").fetch("limit")
    end
    [Duel.benchmarks, Duel.records].each(&:clear)
    ranking { DSL.duel_rank("parse", order: %i[ox libxml], cpu: :process, &body) }
    process = Duel.benchmarks.fetch("parse: ox before libxml")

    assert_equal [:process, "process", {}], [process.cpu, process.meta.fetch("rank").fetch("cpu"), process.hooks]
    assert_equal %i[timed], Duel::RANK_JUDGE
  end

  # A plugin's DSL method, out of its kind of run, says where it goes,
  # even where this run doesn't declare that kind (no c.use), and so has
  # no files to name.
  def test_a_method_of_an_undeclared_kind_of_run_says_where_it_goes
    error = assert_raises(ArgumentError) { Duel::DSL.only_in(:check, "duel_check", "c") }

    assert_equal 'duel_check "c": goes in a file of `duel check`, which `duel check` loads, and `duel` doesn\'t', error.message
  end

  # A rank goes in a file of ranks, which only `duel rank` loads, and a
  # benchmark in a file of benchmarks, which it doesn't: each elsewhere
  # fails, saying where it goes.
  def test_ranks_and_benchmarks_go_in_files_of_their_own
    error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b]) { |entry| entry } }

    assert_equal 'duel_rank "r": goes in a file of `duel rank` (c.files(:rank): duel/**/*_rank.rb), which `duel rank` loads, ' \
      "and `duel` doesn't", error.message
    ranking do
      error = assert_raises(ArgumentError) { duel("b") { 1 } }

      assert_equal 'duel "b": goes in a file of `duel` (c.files(:duel): duel/**/*_duel.rb), which `duel` loads, ' \
        "and `duel rank` doesn't", error.message
      error = assert_raises(ArgumentError) { DSL.duel_process("p", code: "1") }

      assert_match(/\Aduel_process "p": goes in a file of `duel` /, error.message)
    end
    Duel.config.benchmarks = %w[a.rb b.rb]
    error = with_env(Duel::MODE => "check") { assert_raises(ArgumentError) { duel("b") { 1 } } }

    assert_equal 'duel "b": goes in a file of `duel` (c.files(:duel): a.rb, b.rb), which `duel` loads, and `duel check` doesn\'t', error.message
    assert_nil Duel::DSL.only_in(:duel, "duel", "b"), "in a worker of its own kind of run"
    error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], cpu: :wall) { |entry| entry } }

    assert_match(/\Aduel_rank "r": goes in a file of `duel rank` /, error.message, "before what else is wrong with it")
    ranking do
      error = assert_raises(ArgumentError) { duel("probe", mode: :rank) { 1 } }

      assert_equal 'duel "probe": mode: :rank: a rank\'s pairs are duel_rank\'s, which gives each its rank: call duel_rank', error.message
    end
    assert_empty Duel.benchmarks
    assert_empty Duel.record("ranks")
  end

  # Its skip: leaves out what it says why it can't run (given each
  # entry), which no pair has, and the rank says why.
  def test_duel_rank_skips
    given = []
    skip = ->(entry) { (given << entry) && ("#{entry} isn't here" if entry != :b) && (:missing if entry == :d) }
    ranking { DSL.duel_rank("r", order: %i[a b c d e], skip:) { |entry| entry } }

    assert_equal %i[a b c d e], given
    assert_equal({"r" => {"order" => %w[a b c d e], "left_out" => {"d" => "missing"}}}, Duel.record("ranks"))
    assert_equal ["r: a before b", "r: a before c", "r: a before e", "r: b before c", "r: b before e", "r: c before e"], Duel.benchmarks.keys
    ranking { DSL.duel_rank("s", order: %i[a b], skip: ->(_) { "no" }) { |entry| entry } }

    assert_equal({"order" => %w[a b], "left_out" => {"a" => "no", "b" => "no"}}, Duel.record("ranks").fetch("s"), "nothing left to rank")
    error = assert_raises(ArgumentError) { ranking { DSL.duel_rank("s", order: %i[a b]) { |entry| entry } } }

    assert_equal 'duplicate rank "s"', error.message
  end

  # Its cases: each pair has their inputs, and its rank their names (a
  # Hash's keys, or a list's places).
  def test_duel_rank_cases
    ranking do
      DSL.duel_rank("r", order: %i[a b], cases: Class.new(Hash).new.merge!(small: "<a/>", big: "<b/>")) { |entry, input| [entry, input] }
      DSL.duel_rank("s", order: %i[a b], cases: Class.new(Array).new(%w[x y z])) { |entry, input, n| [entry, input, n] }
    end
    r = Duel.benchmarks.fetch("r: a before b")
    s = Duel.benchmarks.fetch("s: a before b")

    assert_equal [["<a/>", "<b/>"], %w[small big]], [r.cases, r.meta.fetch("rank").fetch("cases")]
    assert_equal [%w[x y z], %w[1 2 3]], [s.cases, s.meta.fetch("rank").fetch("cases")]
  end

  # Fewer than two entries make no pair, and a rank's pairs are its
  # file's, as a benchmark is.
  def test_duel_rank_of_its_file
    ranking do
      in_file("/duel/parse_rank.rb", <<~RUBY)
        duel_rank("none", order: []) { |entry| entry }
        duel_rank("one", order: [:a]) { |entry| entry }
        duel_rank("two", order: %i[a b]) { |entry, n| [entry, n] }
      RUBY

      assert_equal [["two: a before b", "/duel/parse_rank.rb"]], Duel.benchmarks.values.map { |d| [d.name, d.file] }
      Duel.defining("/duel/caller_rank.rb") { DSL.duel_rank("three", order: Class.new(Array).new(%i[a b])) { |entry| entry } }

      assert_equal "/duel/caller_rank.rb", Duel.benchmarks.fetch("three: a before b").file, "a DSL method's caller's, as #duel's"
      assert_equal %w[none one two three], Duel.record("ranks").keys
    end
  end

  # Its order is an Array of entries whose names differ, its skip nil or
  # what responds to #call, its cases a Hash or an Array of some, its
  # limit a finite ratio above 1, its cpu :thread or :process, and its block
  # takes the entry (and the case's input, with cases, and the
  # iterations, at most): what isn't fails, saying why, and defines
  # nothing.
  def test_duel_rank_checks_what_its_given
    ranking do
      [nil, "a b", {a: 1}].each do |order|
        error = assert_raises(ArgumentError) { DSL.duel_rank("r", order:) { |entry| entry } }

        assert_equal %(duel_rank "r": order: is an Array of the entries, fastest first, not #{order.inspect}), error.message
      end
      error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: [:a, "a", :b, :c, :b]) { |entry| entry } }

      assert_equal 'duel_rank "r": order: names a, b more than once', error.message
      [1, 1.0, 0.5, "1.1", false, Float::INFINITY, Complex(1.1, 0)].each do |limit|
        error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], limit:) { |entry| entry } }

        assert_equal %(duel_rank "r": limit: is a ratio above 1 (1.05, say), not #{limit.inspect}), error.message
      end
      [nil, "thread", :wall].each do |cpu|
        error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], cpu:) { |entry| entry } }

        assert_equal %(duel_rank "r": cpu: is :thread or :process, not #{cpu.inspect}), error.message
      end
      [proc {}, proc { |a, b, c| [a, b, c] }, proc { |*entries| entries }].each do |body|
        error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], &body) }

        assert_equal 'duel_rank "r": give the block the entry to run: { |entry| ... }, or { |entry, n| ... }', error.message
      end
      error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b]) }

      assert_equal 'duel_rank "r": give the block the entry to run: { |entry| ... }, or { |entry, n| ... }', error.message, "no block"
      assert_empty Duel.benchmarks
      assert_empty Duel.record("ranks")
    end
  end

  # Its skip is nil or what responds to #call, its cases a Hash or an
  # Array of some, and with cases, its block takes the entry and the
  # case's input (and the iterations, at most).
  def test_duel_rank_checks_its_skip_and_cases
    ranking do
      ["no", :a, true].each do |skip|
        error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], skip:) { |entry| entry } }

        assert_equal %(duel_rank "r": skip: is a lambda, given an entry, that says why it's left out, or nil, not #{skip.inspect}), error.message
      end
      [{}, [], "a", 1].each do |cases|
        error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], cases:) { |entry, input| [entry, input] } }

        assert_equal %(duel_rank "r": cases: is a Hash of inputs by name, or an Array of them, not #{cases.inspect}), error.message
      end
      error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], cases: {:small => 1, "small" => 2, :large => 3}) { |entry, input| [entry, input] } }

      assert_equal 'duel_rank "r": cases: names small more than once (as a Symbol and a String, say)', error.message
      error = assert_raises(ArgumentError) do
        DSL.duel_rank("r", order: %i[a b], cases: {:small => 1, "small" => 2, :large => 3, "large" => 4}) { |entry, input| [entry, input] }
      end

      assert_equal 'duel_rank "r": cases: names small, large more than once (as a Symbol and a String, say)', error.message
      twice = Class.new(Hash).new.merge!(:small => 1, "small" => 2)

      assert_raises(ArgumentError, "a Hash's subclass's names too") { DSL.duel_rank("r", order: %i[a b], cases: twice) { |entry, input| [entry, input] } }
      [proc { |a| a }, proc { |a, b, c, d| [a, b, c, d] }].each do |body|
        error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], cases: [1], &body) }

        assert_equal "duel_rank \"r\": give the block the entry and the case's input to run: { |entry, input| ... }, or " \
          "{ |entry, input, n| ... }", error.message
      end
      assert_empty Duel.benchmarks
    end
  end

  # Its options are its order, its skip, its cases, its limit, its cpu
  # and the hooks (around_iteration around a block given the entry
  # alone, and the case's input, with cases), and its pairs' names are
  # unique, as any benchmark's are.
  def test_duel_rank_options
    ranking do
      error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], judge: :timed, drain: -> {}) { |entry| entry } }

      assert_equal 'duel_rank "r": no option judge, drain (order, skip, cases, limit, cpu, setup, teardown, before_sample, around_iteration, ' \
        "after_iterations)", error.message
      error = assert_raises(ArgumentError) { DSL.duel_rank("r", order: %i[a b], around_iteration: ->(i) { i.call }) { |entry, n| [entry, n] } }

      assert_equal 'duel_rank "r": around_iteration runs around each iteration: give the benchmark\'s block the entry alone', error.message
      error = assert_raises(ArgumentError) do
        DSL.duel_rank("r", order: %i[a b], cases: [1], around_iteration: ->(i) { i.call }) { |entry, input, n| [entry, input, n] }
      end

      assert_equal "duel_rank \"r\": around_iteration runs around each iteration: give the benchmark's block the entry and the case's " \
        "input alone", error.message
      assert_empty Duel.benchmarks
      ranking do
        DSL.duel_rank("r", order: %i[a b], limit: 2, around_iteration: ->(i) { i.call }) { |entry| entry }
        DSL.duel_rank("s", order: %i[a b], limit: 1.01, cases: [1], around_iteration: ->(i) { i.call }) { |entry, input| [entry, input] }
      end

      assert_equal [[2.0, Float], [1.01, Float]], Duel.benchmarks.values.map { |d| d.meta.fetch("rank").fetch("limit").then { |l| [l, l.class] } }
      Duel.benchmarks["u: a before b"] = :taken
      error = assert_raises(ArgumentError) { ranking { DSL.duel_rank("u", order: %i[c a b]) { |entry| entry } } }

      assert_equal 'duplicate benchmark "u: a before b"', error.message
      refute Duel.record("ranks").key?("u"), "defined once its pairs are"
    end
  end

  # Entries with " before " in their names can make two pairs of one
  # name, which fails, saying which, and defines none of the rank's.
  def test_duel_rank_pairs_of_one_name
    error = assert_raises(ArgumentError) do
      ranking { DSL.duel_rank("r", order: ["a before b", "c", "a", "b before c"]) { |entry| entry } }
    end

    assert_equal 'duel_rank "r": ["a before b", "c"] and ["a", "b before c"] would both be the pair "r: a before b before c": ' \
      'give the entries names that don\'t have " before " in them', error.message
    assert_empty Duel.benchmarks
  end

  def test_what_the_runner_learns
    definition = Duel::Definition.new("a", %i[timed peak_memory], "/a_duel.rb", nil)

    assert_equal({"name" => "a", "judge" => %w[timed peak_memory], "process" => nil, "meta" => {}}, definition.to_h)
  end

  # A benchmark's own hooks: lambdas (or procs), one of each there is,
  # and around_iteration's takes the iteration, which a benchmark's block
  # with a parameter can't run.
  def test_hooks_of_a_benchmark
    log = []
    hooks = {setup: -> { log << :setup }, teardown: -> { log << :teardown }, before_sample: proc { log << :before },
             around_iteration: ->(iteration) { iteration.call }, after_iterations: -> { log << :after }}
    definition = duel("hooked", **hooks) { log << :iteration }

    assert_equal hooks, definition.hooks
    error = assert_raises(ArgumentError) { duel("x", around: -> {}, drain: -> {}) { nil } }

    assert_equal 'duel "x": no option around, drain (judge, mode, meta, setup, teardown, before_sample, around_iteration, after_iterations)',
      error.message
    error = assert_raises(ArgumentError) { duel("x", setup: :prepare) { nil } }

    assert_equal "setup: give a block (or a lambda), not :prepare", error.message
    kind = Class.new(Proc).new { |iteration| iteration.call }

    assert_same kind, duel("a kind of proc", around_iteration: kind) { nil }.hooks.fetch(:around_iteration)
    error = assert_raises(ArgumentError) { duel("x", around_iteration: -> {}) { nil } }

    assert_match(/\Aaround_iteration: take the iteration/, error.message)
    error = assert_raises(ArgumentError) { duel("x", around_iteration: ->(iteration) { iteration.call }) { |n| n } }

    assert_equal 'duel "x": around_iteration runs around each iteration: give the benchmark\'s block no parameter', error.message
    assert_equal ["hooked", "a kind of proc"], Duel.benchmarks.keys
  end

  # An around_iteration hook made elsewhere (a plugin's lambda, say).
  AROUND = ->(iteration) { ((@log ||= []) << :around) && iteration.call }

  # A file's hooks are its own, wherever in it they are (and wherever
  # their blocks are made).
  def test_hooks_are_the_files
    in_file("/duel/a_duel.rb", <<~RUBY)
      setup { (@log ||= []) << :first }
      duel("a") { |n| @log << n }
      setup { @log << :second }
      before_sample { @log << :before }
      teardown { @log << :done }
      teardown { @log << :last }
      after_iterations { @log << :after }
    RUBY
    in_file("/duel/b_duel.rb", 'duel("b") { |n| (@log ||= []) << n }')
    in_file("/duel/c_duel.rb", <<~RUBY)
      around_iteration(&AROUND)
      duel("c") { @log << :c }
    RUBY

    assert_equal [:first, :second, :before, 1, :after, :last, :done], run_benchmark("a")
    assert_equal [1], run_benchmark("b"), "none of a_duel.rb's"
    assert_equal %i[around c], run_benchmark("c")
    assert_equal ["/duel/a_duel.rb", "/duel/b_duel.rb", "/duel/c_duel.rb"], Duel.benchmarks.values.map(&:file)
    assert_equal [2, 2, 1, 0, 1], Duel::HOOKS.map { |hook| Duel.file_hooks.fetch("/duel/a_duel.rb").fetch(hook).size }
    error = assert_raises(ArgumentError) { in_file("/duel/d_duel.rb", "before_sample") }

    assert_equal "before_sample: give a block (or a lambda), not nil", error.message
    refute Duel.file_hooks.key?("/duel/d_duel.rb")
  end

  # A plugin's DSL method, in a file of its own, defines a benchmark of
  # the file that calls it: it gets that file's hooks, its own and all,
  # and so does one that a DSL method calling another defines, and a
  # process benchmark, and hooks that a DSL method adds are the calling
  # file's too. Once it's over, a benchmark is its own block's file's
  # again.
  def test_a_dsl_methods_benchmarks_are_the_calling_files
    in_file("/plugin/duel_thing.rb", <<~RUBY)
      Duel::DSL.add(Module.new do
        def duel_thing(name, **options, &body) = duel(name, **options) { instance_exec(&body) }
        def duel_things(name, &body) = %w[a b].each { |side| duel_thing("\#{name} \#{side}", &body) }
        def duel_boot(name) = duel_process(name, "true")
        def log_samples = before_sample { @log << :logged }
      end)
    RUBY
    in_file("/duel/a_duel.rb", <<~RUBY)
      setup { (@log ||= []) << :setup }
      before_sample { @log << :before }
      teardown { @log << :teardown }
      duel_thing("thing") { @log << :thing }
      duel_thing("around", around_iteration: ->(iteration) { (@log << :around) && iteration.call }) { @log << :iteration }
      duel_things("things") { @log << :thing }
      duel_boot("boot")
      duel("plain") { @log << :plain }
      log_samples
    RUBY

    assert_equal %i[setup before logged thing teardown], run_benchmark("thing")
    assert_equal %i[setup before logged around iteration teardown], run_benchmark("around")
    assert_equal [%i[setup before logged thing teardown]] * 2, ["things a", "things b"].map { |name| run_benchmark(name) }
    assert_equal ["/duel/a_duel.rb"] * 6, Duel.benchmarks.values.map(&:file)
    assert_nil Duel.defining_file
  end

  # The file a DSL method's benchmarks are filed under: the outermost
  # given, and none again after (however the block ends).
  def test_defining
    assert_equal [:a, "/a.rb"], Duel.defining("/a.rb") { Duel.defining("/b.rb") { [:a, Duel.defining_file] } }
    assert_nil Duel.defining_file
    assert_raises(RuntimeError) { Duel.defining("/a.rb") { raise "oops" } }
    assert_nil Duel.defining_file
    assert_equal "/b.rb", Duel.defining(nil) { Duel.defining("/b.rb") { Duel.defining_file } }
  end

  def run_benchmark(name)
    harness = Duel::Harness.new(Duel.benchmarks.fetch(name))
    harness.prepare
    harness.run(1, Duel::Sample.new(harness.definition, [], n: 1, counting: false))
    harness.finish
    harness.context.instance_variable_get(:@log)
  end
end

class ConventionsTest < DuelTest
  cover "Duel::Config*"
  cover "Duel::QuietRedefinition*"

  def config(root = @root) = Duel::Config.new(root)

  def setup
    super
    @root = File.join(tmpdir, "gem")
    FileUtils.mkdir_p(File.join(@root, "lib"))
  end

  def test_the_library_is_the_gemspecs
    File.write(File.join(@root, "thing.gemspec"), "")

    assert_equal "thing", config.library
    File.delete(File.join(@root, "thing.gemspec"))
    File.write(File.join(@root, "my-thing.gemspec"), "")

    assert_equal "my/thing", config.library, "dashes are directories"
    File.write(File.join(@root, "lib", "my-thing.rb"), "")

    assert_equal "my-thing", config.library, "unless there's a file by its name"
    File.write(File.join(@root, "other.gemspec"), "")

    assert_nil config.library, "two gemspecs: no telling"
    c = config
    c.library = "explicit"

    assert_equal "explicit", c.library
  end

  def test_a_project_with_ext_and_a_rakefile_is_compiled
    assert_nil config.build
    FileUtils.mkdir_p(File.join(@root, "ext"))

    assert_nil config.build, "no Rakefile"
    File.write(File.join(@root, "Rakefile"), "")
    FileUtils.rm_rf(File.join(@root, "ext"))

    assert_nil config.build, "no ext/"
    FileUtils.mkdir_p(File.join(@root, "ext"))

    assert_equal "bundle exec rake compile", config.build
    c = config
    c.build = "make"

    assert_equal "make", c.build
    c.build = nil

    assert_nil c.build
  end

  def write(root, version)
    FileUtils.mkdir_p(File.join(root, "lib", "probe"))
    File.write(File.join(root, "probe.gemspec"), "")
    File.write(File.join(root, "lib", "probe", "version.rb"), "module Probe; VERSION = #{version.inspect}; end\n")
    File.write(File.join(root, "lib", "probe.rb"), "require_relative \"probe/version\"\nmodule Probe; LOADED = #{version.inspect}; end\n")
    root
  end

  # Under `bundle exec`, the candidate's gemspec has already loaded its
  # version file: the baseline loads its own over it, quietly.
  def test_loading_a_baseline_over_the_candidates_files
    candidate = write(File.join(tmpdir, "candidate"), "2.0")
    base = write(File.join(tmpdir, "base"), "1.0")
    require File.join(candidate, "lib", "probe", "version")
    _, err = capture_io { Duel::Config.new(candidate).load_into(base) }

    assert_equal ["1.0", "1.0"], [Probe::VERSION, Probe::LOADED]
    assert_empty err, "no warning about redefining VERSION"
    assert_equal File.join(base, "lib"), $LOAD_PATH.first
    refute_includes $LOADED_FEATURES, File.join(candidate, "lib", "probe", "version.rb")
  ensure
    Object.send(:remove_const, :Probe) if defined?(Probe)
    $LOAD_PATH.delete(File.join(base, "lib"))
    $LOADED_FEATURES.reject! { |f| f.include?("/probe") }
  end

  # Features (fake ones) of the candidate's lib/, and near it.
  def features(root) = %w[lib/probe/a.rb libs/probe/b.rb probe/c.rb].map { |f| File.join(root, f) }

  # The candidate as it's loaded however its root is written: its files
  # already loaded stay loaded.
  def test_loading_the_candidate
    candidate = write(File.join(tmpdir, "candidate"), "2.0")
    roundabout = File.join(tmpdir, "candidate", "..", "candidate")
    [[roundabout, candidate], [candidate, roundabout]].each do |root, version_root|
      $LOADED_FEATURES.concat(features(candidate))
      Duel::Config.new(root).load_into(version_root)

      assert_equal "2.0", Probe::LOADED
      assert_empty features(candidate) - $LOADED_FEATURES
      Object.send(:remove_const, :Probe)
      $LOADED_FEATURES.reject! { |f| f.include?("/probe") }
    end
  ensure
    Object.send(:remove_const, :Probe) if defined?(Probe)
    $LOAD_PATH.delete(File.join(candidate, "lib"))
    $LOAD_PATH.delete(File.join(roundabout, "lib"))
    $LOADED_FEATURES.reject! { |f| f.include?("/probe") }
  end

  def test_loading_a_baseline_forgets_the_candidates_lib_only
    candidate = write(File.join(tmpdir, "candidate"), "2.0")
    base = write(File.join(tmpdir, "base"), "1.0")
    $LOADED_FEATURES.concat(features(candidate))
    Duel::Config.new(File.join(tmpdir, "base", "..", "candidate")).load_into(base)

    assert_equal "1.0", Probe::LOADED
    assert_equal features(candidate).drop(1), features(candidate) & $LOADED_FEATURES
  ensure
    Object.send(:remove_const, :Probe) if defined?(Probe)
    $LOAD_PATH.delete(File.join(base, "lib"))
    $LOADED_FEATURES.reject! { |f| f.include?("/probe") }
  end

  def test_quiet_redefinition_only_silences_redefinitions_and_only_while_loading
    _, err = capture_io do
      Duel::QuietRedefinition.during do
        Warning.warn("x: warning: already initialized constant X\n")
        Warning.warn("y: warning: something else\n")
      end
      Warning.warn("z: warning: already initialized constant Z\n")
    end

    assert_equal "y: warning: something else\nz: warning: already initialized constant Z\n", err
  end
end
