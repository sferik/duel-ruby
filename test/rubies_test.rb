# frozen_string_literal: true

require_relative "test_helper"

# The Ruby each version runs on: the runner's, a path, what a block says,
# or what the version's own version file names, found with the version
# managers (faked here: rbenv, mise and asdf as commands, chruby as its
# directories of Rubies).
class RubiesTest < DuelTest
  cover "Duel::Rubies*"

  def setup
    super
    @path = ENV.fetch("PATH")
    @root = File.join(tmpdir, "managers")
  end

  def teardown
    ENV["PATH"] = @path
    super
  end

  # An executable at +path+ (a Ruby's, or a manager's command, by its
  # shell script).
  def executable(path, script = "") = fake_command(path, script)

  # rbenv, mise and asdf, each with Rubies of its own (and chruby's,
  # under @root/rubies), on a PATH with nothing else of theirs. None is
  # one the runner could be (Duel needs Ruby 3.3, which JRuby 9.4 isn't),
  # so a version file that asks for one is looked up with the managers.
  def managers
    skip "the managers (rbenv, chruby, mise, asdf) are Unix's" if windows?

    bin = File.join(@root, "bin")
    executable(File.join(bin, "rbenv"), %([ "$1" = prefix ] && [ -d "#{@root}/rbenv/$2" ] && echo "#{@root}/rbenv/$2" && exit; exit 1))
    executable(File.join(bin, "mise"), %{case "$1 $2" in "where ruby@3.1") echo "#{@root}/mise/3.1.7";; *) exit 1;; esac})
    executable(File.join(bin, "asdf"), %([ "$1 $2" = "where ruby" ] && [ -d "#{@root}/asdf/$3" ] && echo "#{@root}/asdf/$3" && exit; exit 1))
    ENV["PATH"] = [bin, "/bin", "/usr/bin"].join(File::PATH_SEPARATOR)
    {rbenv: executable(File.join(@root, "rbenv", "3.2.6", "bin", "ruby")),
     jruby: executable(File.join(@root, "rbenv", "jruby-9.4.14.0", "bin", "jruby")),
     chruby: executable(File.join(@root, "rubies", "ruby-3.2.10", "bin", "ruby")),
     mise: executable(File.join(@root, "mise", "3.1.7", "bin", "ruby")),
     asdf: executable(File.join(@root, "asdf", "3.0.7", "bin", "ruby"))}
  end

  # The Ruby the version file in a version's tree asks for: +file+, with
  # +contents+.
  def asked(contents, file: ".ruby-version")
    version = File.join(tmpdir, "version-#{contents.hash.abs}")
    FileUtils.mkdir_p(version)
    File.write(File.join(version, file), contents)
    with_constants(Duel::Rubies, CHRUBY: [File.join(@root, "none"), File.join(@root, "rubies")]) do
      Duel::Rubies.find(:version_file, version, "baseline")
    end
  end

  def test_the_runners_by_default
    assert_equal RbConfig.ruby, Duel::Rubies.find(nil, tmpdir, "baseline")
  end

  def test_a_path_or_a_block
    ruby = executable(File.join(tmpdir, "bin", "ruby"))
    roots = []

    assert_equal ruby, Duel::Rubies.find(ruby, tmpdir, "baseline")
    assert_equal ruby, Duel::Rubies.find(->(root) { (roots << root) && ruby }, "/version", "baseline")
    assert_equal ["/version"], roots, "given the version's tree"
    # (JRuby on Windows takes any file for executable.)
    plain = File.join(tmpdir, "plain").tap { |path| File.write(path, "") } unless Duel::Platform::JRUBY_ON_WINDOWS
    [File.join(tmpdir, "nope"), File.join(tmpdir, "bin"), *plain].each do |nope|
      error = assert_raises(Duel::Error) { Duel::Rubies.find(nope, tmpdir, "candidate") }

      assert_equal "the candidate's Ruby (#{nope}) isn't there", error.message
    end
  end

  # From the version file, the first manager that has the Ruby it asks for.
  def test_a_version_file
    rubies = managers

    assert_equal rubies.fetch(:rbenv), asked("ruby-3.2.6\n"), "rbenv's, by its name without ruby-"
    assert_equal rubies.fetch(:jruby), asked("jruby-9.4.14.0"), "JRuby's program"
    assert_equal rubies.fetch(:chruby), asked("3.2"), "chruby's"
    assert_equal rubies.fetch(:mise), asked("ruby-3.1"), "mise's"
    assert_equal rubies.fetch(:asdf), asked("ruby-3.0.7"), "asdf's"
    assert_equal rubies.fetch(:rbenv), asked("ruby 3.2.6\n", file: ".tool-versions")
    assert_equal rubies.fetch(:mise), asked(%([tools]\nruby = "3.1"\n), file: "mise.toml")
    error = assert_raises(Duel::Error) { asked("2.9.9") }

    assert_match %r{\Athe baseline's /\S+/\.ruby-version asks for Ruby 2\.9\.9, which isn't installed with rbenv, chruby, mise or asdf: install it, or set c\.ruby in \.duel\.rb\z},
      error.message
  end

  # The runner's own Ruby, where it's the one asked for, before any
  # manager's of that name.
  def test_a_version_file_asking_for_the_runners_own_that_a_manager_has
    runner = (RUBY_ENGINE == "ruby") ? RUBY_ENGINE_VERSION : "#{RUBY_ENGINE}-#{RUBY_ENGINE_VERSION}"
    managers
    executable(File.join(@root, "rbenv", runner, "bin", "ruby"))

    assert_equal RbConfig.ruby, asked(runner)
  end

  # What Bundler set is undone, but the PATH, and without Bundler, there's
  # nothing to.
  def test_unbundled
    before = {"PATH" => "/bin", "RUBYLIB" => "/same", "RUBYOPT" => "-W0", "GEM_HOME" => "back", "LANG" => "C", "UNSET_SINCE" => "1"}
    env = {"PATH" => "/bundle/bin:/bin", "RUBYLIB" => "/same".dup, "RUBYOPT" => "-W0 -rbundler/setup", "BUNDLE_GEMFILE" => "/Gemfile", "BUNDLER_VERSION" => "4",
           "LANG" => "en", "APP_KEY" => "set since", "MY_BUNDLE_X" => "mine"}
    bundler = Module.new.tap { |m| m.define_singleton_method(:unbundled_env) { before } }

    assert_equal({"RUBYOPT" => "-W0", "BUNDLE_GEMFILE" => nil, "BUNDLER_VERSION" => nil, "GEM_HOME" => "back"}, with_constants(Object, Bundler: bundler) { Duel::Rubies.unbundled(env) })
    with_constants(Object, Bundler: nil) do
      Object.send(:remove_const, :Bundler)

      assert_empty Duel::Rubies.unbundled(env)
    end
    with_constants(Object, Bundler: Module.new.tap { |m| m.define_singleton_method(:unbundled_env) { ENV.to_h.merge("BUNDLE_NEW" => "1") } }) do
      assert_equal({"BUNDLE_NEW" => "1"}, Duel::Rubies.unbundled, "from the runner's own")
    end
  end

  # Asked in the environment its workers get, but RUBYOPT.
  def test_an_engine_in_an_environment
    ruby = fake_command(File.join(tmpdir, "odd"), %(printf "$KIND-$RUBYOPT"))

    assert_equal "jruby-", Duel::Rubies.engine(ruby, {"KIND" => "jruby", "RUBYOPT" => "-W0"})
  end

  def test_installed
    rubies = managers

    assert_equal rubies.fetch(:rbenv), Duel::Rubies.installed("3.2.6")
    assert_nil Duel::Rubies.installed("2.9.9")
  end

  # A manager's Ruby that isn't there (half removed, say) is no Ruby.
  # A Ruby on Windows, whose program is ruby.exe (JRuby's, jruby.exe).
  def test_a_windows_rubys_program
    managers
    ruby = executable(File.join(@root, "rubies", "ruby-2.7.8", "bin", "ruby.exe"))
    jruby = executable(File.join(@root, "rubies", "jruby-9.3.15.0", "bin", "jruby.exe"))

    assert_equal [ruby, jruby], [asked("ruby-2.7.8"), asked("jruby-9.3.15.0")]
  end

  def test_a_manager_without_the_program
    managers
    FileUtils.rm_f(File.join(@root, "rbenv", "3.2.6", "bin", "ruby"))

    assert_raises(Duel::Error) { asked("3.2.6") }
  end

  # The runner's own Ruby, where it's the one asked for, though no
  # manager has it (installed by CI's setup step, say). Another still
  # fails.
  def test_a_version_file_asking_for_the_runners_own
    ENV["PATH"] = ["/bin", "/usr/bin"].join(File::PATH_SEPARATOR)
    prefix = (RUBY_ENGINE == "ruby") ? "" : "#{RUBY_ENGINE}-"
    partial = RUBY_ENGINE_VERSION.split(".").first(2).join(".")

    assert_equal RbConfig.ruby, asked("#{prefix}#{RUBY_ENGINE_VERSION}\n")
    assert_equal RbConfig.ruby, asked("#{prefix}#{partial}"), "by its first parts"
    assert_equal RbConfig.ruby, asked("#{RUBY_ENGINE} #{RUBY_ENGINE_VERSION}\n", file: ".tool-versions") if RUBY_ENGINE == "ruby"
    assert_raises(Duel::Error) { asked("#{prefix}#{RUBY_ENGINE_VERSION}9") }
  end

  # Whether a version file's version is the runner's Ruby, as the
  # managers match one.
  def test_whether_the_runners_own_is_asked_for
    {"3.4.11" => true, "ruby-3.4.11" => true, "3.4" => true, "ruby-3" => true, "3.4.1" => false, "3.5" => false,
     "jruby-3.4.11" => false, "latest" => false, "ruby-3.4.11-preview1" => false, "x3.4.11" => false}.each do |version, runners|
      assert_equal runners, Duel::Rubies.runner_asked?(version, engine: "ruby", engine_version: "3.4.11"), version
    end
    {"jruby-10.1.2.0" => true, "jruby-10.1" => true, "10.1.2.0" => false, "truffleruby-10.1.2.0" => false}.each do |version, runners|
      assert_equal runners, Duel::Rubies.runner_asked?(version, engine: "jruby", engine_version: "10.1.2.0"), version
    end
    {"jruby-10.1.4.0-SNAPSHOT" => true, "jruby-10.1" => true, "jruby-10.1.4.0" => false, "jruby-10.1.4.0-SNAPSHOT9" => false,
     "10.1.4.0-SNAPSHOT" => false}.each do |version, runners|
      assert_equal runners, Duel::Rubies.runner_asked?(version, engine: "jruby", engine_version: "10.1.4.0-SNAPSHOT"), "a development version: #{version}"
    end
    assert Duel::Rubies.runner_asked?("truffleruby+graalvm-24.1.0", engine: "truffleruby", engine_version: "24.1.0")
    refute Duel::Rubies.runner_asked?("truffleruby+-24.1.0", engine: "truffleruby", engine_version: "24.1.0"), "a + names more"
    assert_equal Duel::Rubies.runner_asked?(RUBY_ENGINE_VERSION, engine: RUBY_ENGINE, engine_version: RUBY_ENGINE_VERSION),
      Duel::Rubies.runner_asked?(RUBY_ENGINE_VERSION), "the runner's, by default"
  end

  def test_without_a_version_file_the_runners
    assert_equal RbConfig.ruby, Duel::Rubies.find(:version_file, "/", "baseline")
  end

  def test_reading_version_files
    file = ->(name, contents) { File.join(tmpdir, name).tap { |path| File.write(path, contents) } }

    assert_equal "ruby-3.4.1", Duel::Rubies.read(file.call(".ruby-version", "ruby-3.4.1\n"))
    assert_nil Duel::Rubies.read(file.call(".ruby-version", "\n"))
    assert_equal "3.4.1", Duel::Rubies.read(file.call(".tool-versions", "nodejs 20.1\nruby\t3.4.1 3.3.0\n"))
    assert_equal "3.4.2", Duel::Rubies.read(file.call(".tool-versions", "ruby   3.4.2\n"))
    assert_nil Duel::Rubies.read(file.call(".tool-versions", "nodejs 20.1\njruby 1\n"))
    {%([tools]\nruby = "3.4") => "3.4", %([env]\nX = "1"\n\n[tools]\nnode = "20"\n"ruby" = ["3.3.1", "3.2"]\n) => "3.3.1",
     %([tools]\n  ruby = { version = "3.2.2", x = "y" }\n) => "3.2.2", %([tools]\nnode = "20"\n[env]\nruby = "no"\n) => nil,
     %([tools] \nrubyx = "1"\njruby = "2"\n) => nil, %(ruby = "3"\n) => nil, %([tools]\nruby="3.1") => "3.1",
     %(# see [tools] below\n[env]\nruby = "no"\n[tools]\n  ruby  =  [  "3.0.1"]\n) => "3.0.1",
     %([tools]\nruby={version="2.7.8"}\n) => "2.7.8", %([tools]\nruby = {  version  =  "2.6.1" }\n) => "2.6.1"}.each do |toml, version|
      read = [Duel::Rubies.read(file.call("mise.toml", toml)), Duel::Rubies.read(file.call(".mise.toml", toml))]

      assert_equal [version, version], read, toml
    end
  end

  # The nearest that names a Ruby, from the version's tree up, and in a
  # directory, .ruby-version first.
  def test_the_nearest_version_file
    inner = FileUtils.mkdir_p(File.join(tmpdir, "a", "b", "c")).first
    File.write(File.join(tmpdir, "a", ".tool-versions"), "ruby 3.3.0\n")
    File.write(File.join(tmpdir, "a", "b", ".tool-versions"), "nodejs 20\n")

    assert_equal [File.join(tmpdir, "a", ".tool-versions"), "3.3.0"], Duel::Rubies.requested(File.join(inner, "..", "c"))
    File.write(File.join(tmpdir, "a", ".ruby-version"), "3.4.0\n")

    assert_equal [File.join(tmpdir, "a", ".ruby-version"), "3.4.0"], Duel::Rubies.requested(inner)
    assert_nil Duel::Rubies.requested("/")
    assert_equal [File.join(Dir.chdir(tmpdir) { Dir.pwd }, "a", ".ruby-version"), "3.4.0"], Dir.chdir(tmpdir) { Duel::Rubies.requested("a/b") },
      "from a full path"
  end

  # As chruby matches: the Ruby of that name, else the last (by name) of
  # those whose names have it, /opt/rubies' first.
  def test_chruby
    opt = File.join(@root, "opt")
    home = File.join(@root, "home-2.7")
    %w[ruby-3.2.1 ruby-3.2.10].each { |name| FileUtils.mkdir_p(File.join(opt, name)) }
    %w[3.2 ruby-3.2.2].each { |name| FileUtils.mkdir_p(File.join(home, name)) }
    with_constants(Duel::Rubies, CHRUBY: [opt, home]) do
      assert_equal File.join(home, "3.2"), Duel::Rubies.chruby("3.2")
      assert_equal File.join(opt, "ruby-3.2.10"), Duel::Rubies.chruby("3.2.1")
      assert_equal File.join(home, "ruby-3.2.2"), Duel::Rubies.chruby("ruby-3.2")
      assert_nil Duel::Rubies.chruby("2.7")
    end
    assert_equal ["/opt/rubies", File.join(Dir.home, ".rubies")], Duel::Rubies::CHRUBY
  end

  def test_commands
    assert_equal "hi", Duel::Rubies.command("sh", "-c", "echo '  hi  '; echo oops >&2")
    assert_nil Duel::Rubies.command("sh", "-c", "echo hi; exit 1")
    assert_nil Duel::Rubies.command("duel-no-such-program")
  end

  # What starts a Ruby: itself, but on JRuby on Windows, the JVM's own
  # command, as `jruby -Xcommand` says it (one argument a line, the
  # arguments it was given last), with the environment given.
  def test_launch
    jvm = %([ "$1" = -Xcommand ] || exit 1; printf 'java.exe\r\n-Dopts=%s\r\norg/jruby/Main\r\n' "$JRUBY_OPTS"; shift; for a in "$@"; do printf '%s\r\n' "$a"; done)
    jruby = fake_command(File.join(tmpdir, "jruby"), jvm)
    env = {"JRUBY_OPTS" => "-J-Xbatch"}

    assert_equal %w[java.exe -Dopts=-J-Xbatch org/jruby/Main], Duel::Rubies.launch(jruby, "jruby", env, windows: true)
    assert_equal [jruby], Duel::Rubies.launch(jruby, "jruby", env, windows: false), "off Windows"
    assert_equal [jruby], Duel::Rubies.launch(jruby, "ruby", env, windows: true), "on CRuby"
    assert_equal %w[java.exe -Dopts=-J-Xbatch org/jruby/Main], with_constants(Duel::Platform, WINDOWS: true) { Duel::Rubies.launch(jruby, "jruby", env) },
      "by default, on Windows"
    assert_equal [RbConfig.ruby], Duel::Rubies.launch(RbConfig.ruby, RUBY_ENGINE, env), "by default, here" unless windows? && RUBY_ENGINE == "jruby"
    failing = fake_command(File.join(tmpdir, "failing"), "#{jvm}\nexit 1")

    assert_equal [failing], Duel::Rubies.launch(failing, "jruby", env, windows: true), "one that fails: itself"
    old = fake_command(File.join(tmpdir, "old"), "echo jruby 9.1")

    assert_equal [old], Duel::Rubies.launch(old, "jruby", env, windows: true), "one that doesn't say: itself"
    missing = File.join(tmpdir, "missing")

    assert_equal [missing], Duel::Rubies.launch(missing, "jruby", env, windows: true), "one that isn't there: itself"
  end

  # A Ruby's engine: the runner's own, or what the Ruby says (without the
  # runner's RUBYOPT, which may load its bundle), or "ruby" where it can't
  # say.
  def test_engine
    assert_equal RUBY_ENGINE, stub(Open3, :capture3, ->(*) { flunk "asked the runner's" }) { Duel::Rubies.engine(RbConfig.ruby) }, "its own"
    jruby = fake_command(File.join(tmpdir, "jruby"), %(echo noise >&2\n[ -z "$RUBYOPT" ] && [ "$*" = "--disable-gems -e print RUBY_ENGINE" ] && printf jruby))

    found = nil
    _, err = capture_subprocess_io do
      found = stub(ENV, :[], ->(name) { (name == "RUBYOPT") ? "-rbundler/setup" : nil }) { Duel::Rubies.engine(jruby) }
    end

    assert_equal "jruby", found
    assert_empty err, "what it says on stderr isn't shown"
    failing = fake_command(File.join(tmpdir, "failing"), "printf jruby\nexit 1")

    assert_equal "ruby", Duel::Rubies.engine(failing), "it failed"
    assert_equal "ruby", Duel::Rubies.engine(File.join(tmpdir, "missing")), "it isn't there"
  end

  # On JRuby, a worker's JVM compiles in the foreground, with the serial
  # collector, after whatever JRUBY_OPTS has (the environment's, or else
  # the runner's), but without a second collector, or the same option
  # twice. On any other Ruby, the environment is as it is.
  # A JRuby worker that never collects (c.gc = :off) runs the Epsilon
  # collector, not the serial one, and not with another JRUBY_OPTS
  # chooses. Another Ruby's environment is its own.
  def test_worker_environment_without_a_collector
    unlock = "-J-XX:+UnlockExperimentalVMOptions"
    epsilon = "-J-XX:+UseEpsilonGC"
    off = ->(opts) { Duel::Rubies.worker_environment({}, "jruby", opts, gc: :off).fetch("JRUBY_OPTS") }

    assert_equal "#{unlock} -J-Xbatch #{epsilon}", off.call(nil)
    assert_equal "#{unlock} -J-Xmx4g -J-Xbatch #{epsilon}", off.call("-J-Xmx4g")
    assert_equal "#{unlock} #{epsilon} -J-Xmx8g -J-Xbatch", off.call("#{epsilon} -J-Xmx8g"), "unlocked before it, as the JVM needs"
    assert_equal "#{unlock} #{epsilon} -J-Xbatch", off.call("#{epsilon} #{unlock}"), "once each"
    assert_equal({"E" => "1"}, Duel::Rubies.worker_environment({"E" => "1"}, "ruby", "-J-XX:+UseG1GC", gc: :off))
    error = assert_raises(Duel::Error) { Duel::Rubies.worker_environment({"JRUBY_OPTS" => "-J-XX:+UseG1GC"}, "jruby", nil, gc: :off) }

    assert_equal "c.gc = :off runs JRuby's workers with the Epsilon collector, and JRUBY_OPTS chooses another (-J-XX:+UseG1GC): take it out",
      error.message
  end

  def test_worker_environment
    env = {"E" => "1"}

    assert_same env, Duel::Rubies.worker_environment(env, "ruby", "--dev", gc: :between_samples)
    assert_equal({"E" => "1", "JRUBY_OPTS" => "-J-Xbatch -J-XX:+UseSerialGC"}, Duel::Rubies.worker_environment(env, "jruby", nil, gc: :between_samples))
    assert_equal "--dev -J-Xbatch -J-XX:+UseSerialGC", Duel::Rubies.worker_environment(env, "jruby", "--dev", gc: :between_samples).fetch("JRUBY_OPTS")
    assert_equal "-J-Xmx2g -J-Xbatch -J-XX:+UseSerialGC",
      Duel::Rubies.worker_environment({"JRUBY_OPTS" => "-J-Xmx2g"}, "jruby", "--dev", gc: :between_samples).fetch("JRUBY_OPTS"), "the environment's, over the runner's"
    assert_equal "-J-Xbatch -J-XX:+UseSerialGC", Duel::Rubies.worker_environment({"JRUBY_OPTS" => nil}, "jruby", "--dev", gc: :between_samples).fetch("JRUBY_OPTS"),
      "unset"
    assert_equal "-J-XX:+UseG1GC -J-Xbatch", Duel::Rubies.worker_environment(env, "jruby", "-J-XX:+UseG1GC", gc: :between_samples).fetch("JRUBY_OPTS"), "one collector"
    assert_equal "-J-Xbatch -J-XX:+UseSerialGC", Duel::Rubies.worker_environment(env, "jruby", "-J-Xbatch", gc: :between_samples).fetch("JRUBY_OPTS"), "once each"
    assert_equal "-J-XX:+UseSerialGC -J-Xbatch", Duel::Rubies.worker_environment(env, "jruby", "-J-XX:+UseSerialGC", gc: :between_samples).fetch("JRUBY_OPTS")
    assert_equal "-J-Xbatch -J-XX:+UseSerialGC", Duel::Rubies.worker_environment(env, "jruby", nil, gc: :anytime).fetch("JRUBY_OPTS")
    assert_equal({"E" => "1"}, env, "unchanged")
    saved = ENV.fetch("JRUBY_OPTS", nil)
    ENV["JRUBY_OPTS"] = "--dev"

    assert_equal "--dev -J-Xbatch -J-XX:+UseSerialGC", Duel::Rubies.worker_environment(env, "jruby", gc: :between_samples).fetch("JRUBY_OPTS"), "the runner's"
    ENV.delete("JRUBY_OPTS")

    assert_equal "-J-Xbatch -J-XX:+UseSerialGC", Duel::Rubies.worker_environment(env, "jruby", gc: :between_samples).fetch("JRUBY_OPTS"), "none"
  ensure
    ENV["JRUBY_OPTS"] = saved
  end

  # A version's processes on another Ruby than the runner's get its
  # directory first on PATH, and none of the runner's Ruby's variables.
  def test_environment
    assert_empty Duel::Rubies.environment(RbConfig.ruby)
    skip_links_on_jruby_on_windows
    link = File.join(tmpdir, "ruby")
    File.symlink(RbConfig.ruby, link)

    assert_empty Duel::Rubies.environment(link), "the runner's, by another path"
    assert Duel::Rubies.runner?(link)
    real = File.realpath(RbConfig.ruby)

    assert stub(RbConfig, :ruby, -> { link }) { Duel::Rubies.runner?(real) }, "its, by another path"
    other = executable(File.join(tmpdir, "other", "bin", "ruby"))
    env = Duel::Rubies.environment(other, path: "/usr/bin:/bin")

    assert_equal path_with(File.dirname(other), "/usr/bin:/bin"), env.fetch("PATH")
    assert_equal Duel::Rubies::VARIABLES.to_h { |variable| [variable, nil] }, env.except("PATH")
    assert_includes Duel::Rubies::VARIABLES, "GEM_HOME"
    ENV["PATH"] = "/x"

    assert_equal path_with(File.dirname(other), "/x"), Duel::Rubies.environment(other).fetch("PATH"), "this process's, by default"
    ENV.delete("PATH")

    assert_equal File.dirname(other), Duel::Rubies.environment(other).fetch("PATH"), "or none"
    refute Duel::Rubies.runner?(other)
  end
end
