# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/fake_workers"

# What benchmarks run on (see Duel::Runtime): its Ruby, JIT, options and
# environment, as .duel.rb names it or as it's typed.
class RuntimeTest < DuelTest
  cover "Duel::Runtime"
  cover "Duel::Runtime#*"
  cover "Duel::Runtime.*"
  cover "Duel::Config#runtime"
  cover "Duel.runtime"

  def runtime(**options) = Duel::Runtime.new("r", root: tmpdir, **options)

  # What its workers on the runner's Ruby (as if +engine+ were its) get.
  def environment(engine, inherited: {}, **options)
    made = runtime(**options)
    made.with_options(made.environment(RbConfig.ruby, engine), engine, inherited: inherited)
  end

  def test_as_its_typed
    parsed = lambda do |text|
      found = Duel::Runtime.parse(text)
      [found.name, found.instance_variable_get(:@ruby), found.jit]
    end

    assert_equal ["ruby-4.0.1", "ruby-4.0.1", nil], parsed.call("ruby-4.0.1")
    assert_equal ["ruby-4.0.1+zjit", "ruby-4.0.1", :zjit], parsed.call("ruby-4.0.1+zjit")
    assert_equal ["+yjit", RbConfig.ruby, :yjit], parsed.call("+yjit"), "the runner's Ruby"
    assert_equal ["truffleruby+graalvm-24.1.0", "truffleruby+graalvm-24.1.0", nil], parsed.call("truffleruby+graalvm-24.1.0")
    assert_equal ["truffleruby+graalvm-24.1.0+none", "truffleruby+graalvm-24.1.0", :none], parsed.call("truffleruby+graalvm-24.1.0+none")
    assert_equal ["ruby-4.0.1+", "ruby-4.0.1+", nil], parsed.call("ruby-4.0.1+"), "no JIT's"
    assert_equal ["yjit", "yjit", nil], parsed.call("yjit"), "a Ruby's name, as it has no +"
  end

  def test_named
    config = Duel::Config.new(tmpdir)
    named = config.runtime(:jit, jit: :yjit)

    assert_same named, Duel::Runtime.named("jit", config)
    assert_equal ["jit", :yjit], [named.name, named.jit]
    assert_equal "+zjit", Duel::Runtime.named("+zjit", config).name
    assert_equal({"jit" => named}, config.runtimes)
    assert_empty Duel::Config.new(tmpdir).runtimes
  end

  def test_names_that_cant_be
    config = Duel::Config.new(tmpdir)
    config.runtime("java-21.0_1")

    assert_equal 'c.runtime "java-21.0_1": named more than once', assert_raises(Duel::Error) { config.runtime(:"java-21.0_1") }.message
    ["", "+yjit", "-a", "a b", "a\nb"].each do |name|
      error = assert_raises(Duel::Error) { config.runtime(name) }

      assert_equal "c.runtime #{name.inspect}: give a name of letters, digits, _, . and -", error.message
    end
  end

  def test_options_that_cant_be
    {ruby: [:jruby, "a Ruby's version, or its path"], jit: ["yjit", "one of :none, :yjit, :zjit, :c1, :c2"],
     options: [[1], "a String, or a list of them"], env: [{"A" => 1}, "a Hash of Strings (or nil, to unset one)"],
     java_home: [21, "a JVM's directory"], bundle: ["no", "true or false"]}.each do |option, (value, give)|
      error = assert_raises(Duel::Error) { runtime(option => value) }

      assert_equal "the runtime r's #{option}: is #{value.inspect}: give #{give}", error.message
    end
    [{ruby: ""}, {env: []}, {env: {a: "1"}}, {options: nil}].each { |options| assert_raises(Duel::Error) { runtime(**options) } }
  end

  def test_its_ruby
    ruby = fake_command(File.join(tmpdir, "bin", "ruby"), "")

    assert_nil runtime.ruby, "the one a version would run on anyway"
    assert_equal ruby, runtime(ruby: "bin/#{File.basename(ruby)}").ruby, "from the project's root"
    assert_equal ruby, Duel::Config.new(tmpdir).runtime(:a, ruby: "./bin/#{File.basename(ruby)}").ruby
    assert_equal "/found", stub(Duel::Rubies, :installed, ->(version) { "/found" if version == "4.0" }) { runtime(ruby: "4.0").ruby }
    error = assert_raises(Duel::Error) { stub(Duel::Rubies, :installed, ->(_) {}) { runtime(ruby: "4.0").ruby } }

    assert_equal "the runtime r asks for Ruby 4.0, which isn't installed with rbenv, chruby, mise or asdf: install it, give its path, " \
      "or name a runtime with c.runtime in .duel.rb", error.message
  end

  # Its engine may need its environment to start (a JVM's, say).
  def test_its_engine
    ruby = fake_command(File.join(tmpdir, "jruby"), %(printf "$KIND-$BUNDLED"))
    set = {"BUNDLED" => "no"}

    assert_equal "jruby-no", stub(Duel::Rubies, :unbundled, -> { set }) { runtime(env: {"KIND" => "jruby"}, bundle: false).engine(ruby) }
    assert_equal "jruby-", stub(Duel::Rubies, :unbundled, -> { set }) { runtime(env: {"KIND" => "jruby"}).engine(ruby) }
  end

  def test_crubys_jits
    off = {Duel::RUNTIME => "r", "RUBY_YJIT_ENABLE" => nil, "RUBY_ZJIT_ENABLE" => nil}

    assert_equal({Duel::RUNTIME => "r"}, environment("ruby"), "its own default")
    assert_equal off, environment("ruby", jit: :none)
    assert_equal off.merge("RUBY_YJIT_ENABLE" => "1"), environment("ruby", jit: :yjit)
    assert_equal off.merge("RUBY_ZJIT_ENABLE" => "1"), environment("ruby", jit: :zjit)
  end

  # CRuby's JITs, exported for it, aren't asked of another engine, unless
  # the runtime's own environment does.
  def test_crubys_jits_on_another_engine
    none = {"RUBY_YJIT_ENABLE" => nil, "RUBY_ZJIT_ENABLE" => nil}

    %w[jruby truffleruby zruby].each { |engine| assert_equal none.merge(Duel::RUNTIME => "r"), environment(engine) }

    assert_equal none.merge("RUBY_YJIT_ENABLE" => "1", Duel::RUNTIME => "r"), environment("jruby", env: {"RUBY_YJIT_ENABLE" => "1"})
    assert_equal "1", environment("jruby", jit: :c1, env: {"RUBY_YJIT_ENABLE" => "1"}).fetch("RUBY_YJIT_ENABLE")
  end

  def test_other_engines_jits
    name = {Duel::RUNTIME => "r", "RUBY_YJIT_ENABLE" => nil, "RUBY_ZJIT_ENABLE" => nil}

    assert_equal name.merge("JRUBY_OPTS" => "-J-XX:TieredStopAtLevel=1"), environment("jruby", jit: :c1)
    assert_equal name.merge("JRUBY_OPTS" => "--dev -J-XX:-TieredCompilation"), environment("jruby", jit: :c2, inherited: {"JRUBY_OPTS" => "--dev"})
    assert_equal name.merge("JRUBY_OPTS" => "-Xcompile.mode=OFF"), environment("jruby", jit: :none)
    assert_equal name.merge("TRUFFLERUBYOPT" => "--experimental-options --engine.Compilation=false"), environment("truffleruby", jit: :none)
    [["ruby", :c1, "one of none, yjit, zjit"], ["jruby", :yjit, "one of none, c1, c2"], ["truffleruby", :c2, "one of none"],
      ["zruby", :none, "no JIT"]].each do |engine, jit, give|
      error = assert_raises(Duel::Error) { environment(engine, jit: jit) }

      assert_equal "the runtime r asks for the JIT #{jit}, which #{engine} doesn't have: give #{give}", error.message
    end
  end

  def test_options
    name = {Duel::RUNTIME => "r"}

    assert_equal name.merge("RUBYOPT" => "-W0 --yjit-call-threshold=5"),
      environment("ruby", options: "--yjit-call-threshold=5", inherited: {"RUBYOPT" => "-W0"}), "after the runner's"
    assert_equal name.merge("RUBYOPT" => "-a -b"), environment("ruby", options: %w[-a -b], env: {"RUBYOPT" => nil}, inherited: {"RUBYOPT" => "-W0"}),
      "over its own environment's"
    assert_equal name.merge("RUBY_YJIT_ENABLE" => nil, "RUBY_ZJIT_ENABLE" => nil, "JRUBY_OPTS" => "-J-XX:TieredStopAtLevel=1 -J-Xmx1g"),
      environment("jruby", jit: :c1, options: "-J-Xmx1g")
  end

  def test_options_that_its_ruby_wouldnt_read
    assert_equal "r", environment("zruby")[Duel::RUNTIME], "none to read"
    error = assert_raises(Duel::Error) { environment("zruby", options: "-W0") }

    assert_equal "the runtime r has options, and zruby reads none from its environment: give ruby: the path of a script that runs it with them",
      error.message
  end

  # Where its workers fail to start in the bundle, it may be the bundle.
  def test_bundled
    with_env("BUNDLE_GEMFILE" => "/Gemfile") do
      assert_equal "The runtime r loads the bundle: install it for that Ruby, or if it can't load Bundler, name the runtime in .duel.rb " \
        "with bundle: false", runtime.bundled
      assert_nil runtime(bundle: false).bundled
    end
    with_env("BUNDLE_GEMFILE" => nil) { assert_nil runtime.bundled }
  end

  # What prepares a version runs without its options, and without those
  # the runner was started with, which start Bundler.
  def test_options_are_the_workers_alone
    with_env("RUBYOPT" => "-rbundler/setup") do
      refute runtime(options: "-W0").environment(RbConfig.ruby, "ruby").key?("RUBYOPT")
      refute runtime(jit: :c1).environment(RbConfig.ruby, "jruby").key?("JRUBY_OPTS")
    end
  end

  # As many variables, of as many bytes, over the runner's.
  def test_padding
    inherited = {"HOME" => "/home", "GONE" => "1"}
    envs = [{"DUEL_RUNTIME" => "interpreter", "GONE" => nil}, {"DUEL_RUNTIME" => "é", "A" => "1", "B" => "2"}, {}]
    added = Duel::Runtime.padding(envs, inherited: inherited)
    whole = envs.zip(added).map { |env, its| env.merge(its) }.map { |env| inherited.merge(env).compact }

    assert_equal [1, 1], [whole.map(&:size).uniq.size, whole.map { |env| env.sum { |pair| pair.sum(&:bytesize) } }.uniq.size]
    assert_equal [%w[DUEL_PAD_0 DUEL_PAD_1 DUEL_PAD_2 DUEL_PAD], %w[DUEL_PAD], %w[DUEL_PAD_0 DUEL_PAD_1 DUEL_PAD_2 DUEL_PAD]], added.map(&:keys)
    assert_equal [true, [""]], [added.all? { |env| env["DUEL_PAD"].delete(".").empty? }, added.first.fetch_values("DUEL_PAD_0", "DUEL_PAD_1").uniq]
    assert_equal [{"DUEL_PAD" => ""}] * 2, Duel::Runtime.padding([{}, {}])
    with_env("ODD" => "four") { assert_equal ["....", ""], Duel::Runtime.padding([{"ODD" => ""}, {}]).map { |env| env.fetch("DUEL_PAD") } }
  end

  def test_its_environment
    ruby = fake_command(File.join(tmpdir, "other", "ruby"), "")
    set = {"RUBYOPT" => nil, "GEM_HOME" => "/before", "A" => "before"}
    stub(Duel::Rubies, :unbundled, -> { set }) do
      env = runtime(bundle: false, env: {"A" => "1"}, java_home: "jvm").environment(ruby, "ruby")

      assert_equal [nil, true, nil, "1", File.join(tmpdir, "jvm")],
        [env["RUBYOPT"], env.key?("RUBYOPT"), env["GEM_HOME"], env["A"], env["JAVA_HOME"]], "another Ruby's gems aren't the runner's"
      assert_operator env.fetch("PATH"), :start_with?, File.dirname(ruby)
      refute runtime.environment(ruby, "ruby").key?("RUBYOPT"), "in the bundle"
    end
    assert_equal "/mine", environment("jruby", java_home: "/jvm", env: {"JAVA_HOME" => "/mine"}).fetch("JAVA_HOME")
  end

  # The runner's own environment, and directory, unless it's told others.
  def test_defaults
    with_env("RUBYOPT" => "-W1") do
      assert_equal "-W1 -W0", runtime(options: "-W0").with_options({}, "ruby").fetch("RUBYOPT")
    end
    assert_equal File.join(Dir.pwd, "bin/ruby"), Duel::Runtime.new("r", ruby: "bin/ruby").ruby
  end

  def test_described
    assert_equal ["jruby 10, jit: c1", "jruby 10"], [runtime(jit: :c1).described("jruby 10"), runtime.described("jruby 10")]
  end

  def test_a_workers_runtime
    assert_nil Duel.runtime
    assert_equal "zjit", with_env("DUEL_RUNTIME" => "zjit") { Duel.runtime }
    assert_nil with_env("DUEL_RUNTIME" => "") { Duel.runtime }, "as the runner takes it"
  end
end
