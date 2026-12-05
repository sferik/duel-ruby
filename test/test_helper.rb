# frozen_string_literal: true

# SimpleCov's strict profile: line, branch and method coverage, each held
# to 100% (COVERAGE=false to run some of the tests, and mutant runs its
# own).
if ENV["COVERAGE"] != "false" && RUBY_ENGINE == "ruby" && !defined?(Mutant)
  require "simplecov"
  SimpleCov.start("strict") do
    root File.expand_path("..", __dir__)
    skip %r{\A/?test/}
  end
end

require "digest"
require "fileutils"
require "rbconfig"
require "tmpdir"
require "timeout"

# Every directory a run of the tests makes (the workers they start too) is
# under one root of its own, tmp/test/<pid>, reached by a path short enough
# for Unix sockets, /tmp/duel-test-<pid>, which is TMPDIR. (On Windows,
# which has no /tmp, the root itself: a checkout's is short there, as CI
# makes it.) A run that was interrupted (mutant's, say) leaves its root:
# the next run removes it.
module TestDirs
  ROOTS = File.expand_path("../tmp/test", __dir__)
  # (By the host's system, as Duel tells it: JRuby's RUBY_PLATFORM is
  # "java".)
  WINDOWS = RbConfig::CONFIG["host_os"].match?(/mingw|mswin/)

  def self.short(pid) = WINDOWS ? File.join(ROOTS, pid.to_s) : "/tmp/duel-test-#{pid}"

  # Git's sh, on Windows, by the PATH.
  def self.sh
    @sh ||= ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, "sh.exe") }.find { |sh| File.file?(sh) }
  end

  def self.alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM # (someone else's)
    true
  end

  # Removes the roots of runs that are over.
  def self.clear
    Dir.glob(File.join(ROOTS, "*")).each do |root|
      pid = Integer(File.basename(root), exception: false)
      next if pid && alive?(pid)

      FileUtils.rm_rf(root)
      FileUtils.rm_f(short(pid)) if pid && !WINDOWS
    end
  end

  # Makes this run's root, and points TMPDIR at it.
  def self.open
    clear
    root = File.join(ROOTS, Process.pid.to_s)
    FileUtils.mkdir_p(root)
    unless WINDOWS
      FileUtils.rm_f(short(Process.pid))
      File.symlink(root, short(Process.pid))
    end
    ENV["TMPDIR"] = short(Process.pid)
    # (Git looks for a repository no higher than the roots: a test's
    # project, under them, is never taken for a part of Duel's own, even
    # where a mutation of the code leaves it without a repository of its
    # own, so it can't add a worktree, or a branch, to Duel's.)
    ENV["GIT_CEILING_DIRECTORIES"] = File.realpath(ROOTS)
    # (A JIT turned on for every Ruby, by a variable a developer keeps
    # set, is no test's: a fake worker runs none, and Duel fails a worker
    # whose environment turns on a JIT it doesn't run.)
    ENV.delete("RUBY_YJIT_ENABLE")
    ENV.delete("RUBY_ZJIT_ENABLE")
    run = Process.pid
    at_exit do
      next unless Process.pid == run # (not in a process forked from it)

      FileUtils.rm_rf(root)
      FileUtils.rm_f(short(run)) unless WINDOWS
    end
  end
end
TestDirs.open

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
# (The tests use Fiddle themselves, in the fakes they give Duel's calls
# into the operating system: Duel loads it only as it makes a real one,
# which it never does on JRuby.)
require "fiddle"
require "duel"
require "duel/cli"
require "duel/worker"
# Mutant runs the tests itself (and autorun, at exit, would run them all
# again in every one of its processes).
require defined?(Mutant) ? "minitest" : "minitest/autorun"
# Assertions that take only true and false for true and false.
require "minitest/strict"
# Each test file's time, which parallel_tests groups the files by (see
# .github/workflows/test.yml): RECORD_RUNTIME=1 records them. (After
# Minitest, which the logger hooks into only if it's loaded.)
require "parallel_tests/test/runtime_logger" if ENV["RECORD_RUNTIME"]

begin
  # `cover "Duel::Thing*"` tells mutant which tests exercise which code.
  require "mutant/minitest/coverage"
rescue LoadError
  # mutant is CRuby's. Elsewhere, coverage declarations do nothing.
  module Minitest
    class Test
      def self.cover(_expression) = nil
    end
  end
end

# A list that threads add to at once (a lane's workers start at once:
# JRuby's Array isn't safe for that).
class SharedList < Array
  LOCK = Mutex.new

  def <<(item) = LOCK.synchronize { super }
end

class DuelTest < Minitest::Test
  # Under mutant, each test runs in a directory of its own, so whatever a
  # mutation makes of the working directory (Dir.pwd, for a project's
  # root, say) lands there, not in Duel's tree.
  SANDBOXED = defined?(Mutant)

  # A class whose tests start processes can say how long one may run
  # under mutant (hangs_after 5): mutant kills a test that runs past its
  # own timeout (20s), but one that hangs (a mutation of a wait that never
  # ends, say) fails first, so a shard's many such mutations each cost
  # that, not the timeout.
  def self.hangs_after(seconds) = define_method(:hang_after) { seconds }

  def hang_after = nil

  def setup
    if SANDBOXED && hang_after
      test = Thread.current
      seconds = hang_after
      @hang_watch = Thread.new do
        sleep seconds
        test.raise(Timeout::Error, "still running after #{seconds}s")
      end
    end
    if SANDBOXED
      @sandbox_left = Dir.pwd
      Dir.chdir(Dir.mktmpdir("sandbox"))
    end
    @saved_config = Duel.instance_variable_get(:@config)
    # (Some tests set where Git looks no higher, or unset it: every test
    # starts with TestDirs's.)
    @saved_ceiling = ENV.fetch("GIT_CEILING_DIRECTORIES", nil)
    @saved_benchmarks = Duel.benchmarks.dup
    @saved_records = Duel.records.dup
    @saved_hooks = Duel.file_hooks.to_h { |file, hooks| [file, hooks.transform_values(&:dup)] }
    @saved_plugins = Duel.plugins.dup
    @saved_dsl = Duel::DSL::DEFINED.dup
    [Duel.benchmarks, Duel.records, Duel.file_hooks].each(&:clear)
    # A thread's error is raised where it's joined, as Duel expects (mutant
    # would have it raised at once, in the main thread, wherever that is).
    @saved_abort = Thread.abort_on_exception
    Thread.abort_on_exception = false
  end

  def teardown
    @hang_watch&.kill
    Dir.chdir(@sandbox_left) if SANDBOXED
    ENV["GIT_CEILING_DIRECTORIES"] = @saved_ceiling
    Thread.abort_on_exception = @saved_abort
    Duel.config = @saved_config
    Duel.benchmarks.replace(@saved_benchmarks)
    Duel.records.replace(@saved_records)
    Duel.file_hooks.clear.merge!(@saved_hooks) # (keeping its default)
    Duel.plugins.replace(@saved_plugins)
    # (Plugins' DSL methods that the test added: see Duel::DSL.add.)
    (Duel::DSL::DEFINED.keys - @saved_dsl.keys).each do |name|
      Duel::DSL::DEFINED.delete(name)
      Duel::DSL.send(:remove_method, name)
    end
  end

  # The DSL, as files of benchmarks have it (a block's file is where it's
  # written: the test's).
  DSL = Object.new.extend(Duel::DSL)

  def duel(...) = DSL.duel(...)

  # A directory with a short path (for Unix sockets), removed after the run.
  def short_tmpdir = Dir.mktmpdir("dw").tap { |dir| Minitest.after_run { FileUtils.rm_rf(dir) } }

  # What starts this Ruby: on JRuby on Windows, its JVM (as Duel starts
  # it: see Duel::Rubies.launch), whose process is what's measured and
  # killed, not jruby.exe's.
  RUBY_COMMAND = Duel::Rubies.launch(RbConfig.ruby, RUBY_ENGINE, ENV.to_h)

  # A connected pair of sockets: Unix sockets, or where there are none
  # (JRuby on Windows), TCP's, over 127.0.0.1 (as Duel::Control's are).
  def self.socket_pair
    return UNIXSocket.pair if Duel::Control::UNIX

    server, address = Duel::Control.listen("", unix: false)
    client = Duel::Control.connect(address)
    [client, server.accept].tap { server.close }
  end

  def socket_pair = DuelTest.socket_pair

  # (A test of a project reached through a link.)
  def skip_links_on_jruby_on_windows
    skip "JRuby's File.realpath on Windows doesn't resolve a link" if Duel::Platform::JRUBY_ON_WINDOWS
  end

  # A directory for the test, removed after it.
  def tmpdir
    @tmpdir ||= Dir.mktmpdir("duel-test").tap { |dir| Minitest.after_run { FileUtils.rm_rf(dir) } }
  end

  # Whether the tests run on Windows: where what they'd check is Unix's
  # alone (a signal, a shell's command), they skip, saying so.
  def windows? = TestDirs::WINDOWS

  # Windows's exit code for a process that hasn't ended.
  STILL_ACTIVE = 259

  # Whether the process +pid+ is running, or on Unix, ended but not yet
  # waited for (a zombie, which Process.kill(0) finds too). On Windows,
  # Process.kill(0) says only whether there's a process of that pid, which
  # there is for one that ended while anything holds a handle on it (an
  # antivirus scanning it, say), as well as Ruby's until it's waited for,
  # so there it's whether its exit code is still STILL_ACTIVE: but on
  # JRuby, without Fiddle, whose Process.kill says EPERM for one that
  # ended.
  def alive?(pid)
    return running_on_windows?(pid) if windows? && Duel::Native::FIDDLE

    Process.kill(0, pid) && true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end

  def running_on_windows?(pid)
    open_process = Duel::Native.function("OpenProcess", %i[INT INT INT], :INTPTR_T, library: "kernel32")
    handle = open_process.call(Duel::Native::Windows::Spawned::QUERY, 0, pid)
    return false if handle.zero?

    begin
      code = "\0" * 4
      exit_code = Duel::Native.function("GetExitCodeProcess", %i[INTPTR_T VOIDP], :INT, library: "kernel32")
      !exit_code.call(handle, code).zero? && code.unpack1("L") == STILL_ACTIVE
    ensure
      Duel::Native.function("CloseHandle", %i[INTPTR_T], :INT, library: "kernel32").call(handle)
    end
  end

  # Whether StackProf is installed: on CRuby, but not on Windows, which
  # it doesn't run on (the bundle has it on those platforms only).
  def stackprof? = RUBY_ENGINE == "ruby" && !windows?

  # Writes a command at +path+, +script+ for sh, and returns what runs
  # it: +path+, or on Windows, which runs no script by its #!, a .cmd
  # beside it, which runs it with Git's sh (found on the PATH of
  # Windows's runners now, as the command may run without it).
  # Spawning a command by name finds the .cmd there.
  def fake_command(path, script)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#!/bin/sh\n#{script}\n")
    FileUtils.chmod(0o755, path)
    return path unless windows?

    File.write("#{path}.cmd", %(@"#{TestDirs.sh}" "%~dpn0" %*\r\n))
    "#{path}.cmd"
  end

  # What Process.spawn takes to start a process leading a group of its
  # own (on Windows, a console's: see Spawn.group), for
  # end_group to end with what it started.
  def own_group = Duel::Spawn.group

  # Kills the process +pid+ and what it started, and waits for it, if
  # it's still there.
  def end_group(pid)
    Duel::Spawn.kill_tree(pid)
    # (Not on JRuby on Windows, whose Process.wait waits for nothing, or
    # fails, of no errno.)
    Process.wait(pid) unless Duel::Platform::JRUBY_ON_WINDOWS
  rescue Errno::ESRCH, Errno::ECHILD, Errno::EPERM # gone, and waited for
    nil
  end

  # The PATH with +dir+ first.
  def path_with(dir, path = ENV.fetch("PATH")) = [dir, path].join(File::PATH_SEPARATOR)

  # Runs the block with environment variables set (or, nil, unset).
  def with_env(vars)
    saved = vars.keys.to_h { |name| [name, ENV.fetch(name, nil)] }
    vars.each { |name, value| ENV[name] = value }
    yield
  ensure
    saved&.each { |name, value| ENV[name] = value }
  end

  # A child of the test's that has ended (with 3), and not been waited
  # for: once ps says it's a zombie. Windows has no zombies (nor ps -o),
  # so there, once it says it's exiting, and a moment more.
  # Asserts the child +other+ (an ended_child) is still there to wait for,
  # as Duel waited for its own alone. (Not on JRuby on Windows, whose
  # Process.wait waits for nothing.)
  def assert_still_to_wait_for(other, message = nil)
    return if Duel::Platform::JRUBY_ON_WINDOWS

    assert_equal 3, Process.wait2(other).last.exitstatus, message
  end

  def ended_child
    if TestDirs::WINDOWS
      exiting = File.join(tmpdir, "exiting-#{Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)}")
      other = Process.spawn(RbConfig.ruby, "-e", "File.write(ARGV[0], ''); exit 3", exiting)
      sleep 0.01 until File.exist?(exiting)
      sleep 0.2
    else
      other = Process.spawn(RbConfig.ruby, "-e", "exit 3")
      sleep 0.01 until `ps -o stat= -p #{other}`.start_with?("Z")
    end
    other
  end

  # Runs the block in a directory of the test's own, so whatever a
  # mutation of the code writes in the working directory lands there.
  def elsewhere(&) = Dir.chdir(tmpdir, &)

  # Replaces +object+'s method +name+ with +body+ during the block (in
  # which self is +object+).
  def stub(object, name, body)
    original = object.method(name)
    object.define_singleton_method(name, &body)
    yield
  ensure
    if original.owner == object.singleton_class
      object.define_singleton_method(name, original)
    else
      object.singleton_class.remove_method(name)
    end
  end

  # Sets constants of +mod+ during the block (those it had, as they were
  # after).
  def with_constants(mod, constants)
    saved = constants.keys.select { |name| mod.const_defined?(name, false) }.to_h { |name| [name, mod.send(:remove_const, name)] }
    constants.each { |name, value| mod.const_set(name, value) }
    yield
  ensure
    constants.each_key { |name| mod.send(:remove_const, name) if mod.const_defined?(name, false) }
    saved&.each { |name, value| mod.const_set(name, value) }
  end

  # Writes a small project into +dir+: lib/sample.rb, whose Sample.work
  # takes +work+ steps and allocates +allocations+ objects, and (unless
  # +benchmarks+ is nil) duel/sample_duel.rb defining +benchmarks+. (Each
  # step depends on the last, and the result is kept, so a JIT can't
  # skip the steps: TruffleRuby's would drop a plain count.)
  def project(dir, work: 3000, allocations: 0, benchmarks: DEFAULT_BENCHMARKS, extra: "")
    FileUtils.mkdir_p(File.join(dir, "lib"))
    File.write(File.join(dir, "lib", "sample.rb"), <<~RUBY)
      module Sample
        def self.work
          x = 0
          #{work}.times { |i| x = ((x * 31) + i) & 0xffff }
          #{allocations}.times { Object.new }
          @last = x
        end
        #{extra}
      end
    RUBY
    if benchmarks
      FileUtils.mkdir_p(File.join(dir, "duel"))
      File.write(File.join(dir, "duel", "sample_duel.rb"), benchmarks)
    end
    dir
  end

  # Whether this machine counts instructions (see Duel::Metrics::Instructions).
  INSTRUCTIONS = Duel::Metrics::Instructions.available?

  # What counts a benchmark's allocations here: objects on CRuby, bytes
  # on JRuby, and nothing elsewhere.
  ALLOCATION_COUNTS = [Duel::Metrics::Allocations, Duel::Metrics::AllocatedBytes].select(&:available?).flat_map { |m| m.measures.keys }

  # The timed metrics a benchmark of +cpu+ gets here, as reported.
  def timed_metrics(cpu: :thread)
    counter = Duel::Metrics::Instructions.counter
    instructions = INSTRUCTIONS && (cpu == :thread || counter.scope == "process")
    instructions ? %w[instructions cpu] : %w[cpu]
  end

  DEFAULT_BENCHMARKS = <<~RUBY
    require "sample"

    duel("work") { Sample.work }
  RUBY

  # The defaults, but one lane, no warming up, three workers of each
  # version (so pairs, too few for an interval over processes: see
  # Lane#judge_processes), and half an hour at most, unless +overrides+
  # say.
  def settings(**overrides)
    Duel::Settings.defaults.tap do |s|
      s.jobs = 1
      s.processes = 3
      s.time_limit = 1800.0
      s.warm = 0.0
      s.confirm_gap = 0.0 # (no waits between confirmations: see ConfirmTest)
      overrides.each { |key, value| s[key] = value }
    end
  end

  # Each version with nothing prepared, as Runner#prepare would leave
  # them but for its Config#prepare blocks: its tree (the baseline's at
  # +base_root+), on the runner's Ruby, its environment telling its
  # workers they're `duel`'s, and whose side they're on.
  def unprepared(config, settings, base_root)
    {"baseline" => File.expand_path(base_root), "candidate" => File.expand_path(settings.candidate_dir || config.root)}.to_h do |name, root|
      side = Duel::Side.new(name, root, RbConfig.ruby, {}, RUBY_ENGINE)
      side.env = {Duel::MODE => "duel", Duel::SIDE => side.label}
      [name, side]
    end
  end
end
