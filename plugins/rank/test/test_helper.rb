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

require "fileutils"
require "json"
require "stringio"
require "tmpdir"

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "duel/rank"
require "duel/rank/ranking"
require "duel/rank/report"
require "duel/command/rank"
require "duel/testing"
# Mutant runs the tests itself (and autorun, at exit, would run them all
# again in every one of its processes).
require defined?(Mutant) ? "minitest" : "minitest/autorun"
require "minitest/strict"

# Where the tests' directories go, with a path short enough for a
# worker's Unix socket. The process that made it removes it when the
# tests are done (under mutant, a test may be killed before its
# teardown, and minitest's hooks don't run). (Before mutant's coverage
# declarations, which define Mutant themselves.)
module TestFiles
  ROOT = Dir.mktmpdir("drk", Duel::Lane.short_tmp)
  OWNER = Process.pid
  cleanup = -> { FileUtils.rm_rf(ROOT) if Process.pid == OWNER }
  defined?(Mutant) ? at_exit(&cleanup) : Minitest.after_run(&cleanup)
  # (Git looks for a repository no higher: a test's project is never
  # taken for a part of Duel's own.)
  ENV["GIT_CEILING_DIRECTORIES"] = File.realpath(ROOT)
  # (A JIT turned on for every Ruby, by a variable a developer keeps set,
  # is no test's: Duel fails a worker whose environment turns on a JIT
  # it doesn't run.)
  ENV.delete("RUBY_YJIT_ENABLE")
  ENV.delete("RUBY_ZJIT_ENABLE")
end

begin
  # `cover "Duel::Rank*"` tells mutant which tests exercise which code.
  require "mutant/minitest/coverage"
rescue LoadError
  # mutant is CRuby's: elsewhere coverage declarations do nothing.
  module Minitest
    class Test
      def self.cover(_expression) = nil
    end
  end
end

# duel_rank, as files of ranks have it once .duel.rb uses the plugin (see
# Duel::Config#use): once, for every test.
Duel::DSL.add(Duel::Rank::DSL)

class PluginTest < Minitest::Test
  # Under mutant, each test runs in a directory of its own, so whatever a
  # mutation makes of the working directory lands there.
  SANDBOXED = defined?(Mutant)

  def setup
    if SANDBOXED
      @sandbox_left = Dir.pwd
      Dir.chdir(Dir.mktmpdir("sandbox", TestFiles::ROOT))
    end
    @saved_config = Duel.instance_variable_get(:@config)
    @saved_benchmarks = Duel.benchmarks.dup
    @saved_records = Duel.records.dup
    @saved_hooks = Duel.file_hooks.to_h { |file, hooks| [file, hooks.transform_values(&:dup)] }
    [Duel.benchmarks, Duel.records, Duel.file_hooks].each(&:clear)
    # A thread's error is raised where it's joined, as Duel expects.
    @saved_abort = Thread.abort_on_exception
    Thread.abort_on_exception = false
  end

  def teardown
    Dir.chdir(@sandbox_left) if SANDBOXED
    Thread.abort_on_exception = @saved_abort
    Duel.config = @saved_config
    Duel.benchmarks.replace(@saved_benchmarks)
    Duel.records.replace(@saved_records)
    Duel.file_hooks.clear.merge!(@saved_hooks) # (keeping its default)
  end

  # The DSL, as files of ranks have it (a block's file is where it's
  # written: the test's).
  DSL = Object.new.extend(Duel::DSL)

  def duel(...) = DSL.duel(...)

  # A directory for the test, removed after it.
  def tmpdir = @tmpdir ||= Dir.mktmpdir("test", TestFiles::ROOT)

  # Runs the block in a directory of the test's own, so whatever a
  # mutation of the code writes in the working directory lands there.
  def elsewhere(&) = Dir.chdir(tmpdir, &)

  # Runs the block with environment variables set (or, nil, unset).
  def with_env(vars)
    saved = vars.keys.to_h { |name| [name, ENV.fetch(name, nil)] }
    vars.each { |name, value| ENV[name] = value }
    yield
  ensure
    saved&.each { |name, value| ENV[name] = value }
  end

  # Replaces +object+'s method +name+ with +body+ during the block.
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

  # Yields FakeWorkers that every worker process made during the block
  # is (see Duel::Testing.with_fake_workers).
  def with_fake_workers(&) = Duel::Testing.with_fake_workers(&)

  # A configuration of the project at +root+ that uses the plugin.
  def rank_config(root) = Duel::Config.new(root).tap { |config| config.use(:rank) }

  # The defaults, but one lane, no warming up, three workers of each
  # version, and half an hour at most, unless +overrides+ say.
  def settings(**overrides)
    Duel::Settings.defaults.tap do |s|
      s.jobs = 1
      s.processes = 3
      s.time_limit = 1800.0
      s.warm = 0.0
      s.confirm_gap = 0.0
      overrides.each { |key, value| s[key] = value }
    end
  end

  # The benchmarks of a project with no ranks (see #project).
  DEFAULT_BENCHMARKS = <<~RUBY
    require "sample"

    duel("work") { Sample.work }
  RUBY

  # Writes a small project into +dir+: lib/sample.rb, whose Sample.work
  # takes +work+ steps, with +extra+ code, duel/sample_duel.rb defining
  # +benchmarks+, and a .duel.rb that uses the plugin. (Each step depends
  # on the last, and the result is kept, so a JIT can't skip the steps.)
  def project(dir, work: 3000, benchmarks: DEFAULT_BENCHMARKS, extra: "")
    Duel::Testing.project(dir,
      "lib/sample.rb" => <<~RUBY,
        module Sample
          def self.work
            x = 0
            #{work}.times { |i| x = ((x * 31) + i) & 0xffff }
            @last = x
          end
          #{extra}
        end
      RUBY
      "duel/sample_duel.rb" => benchmarks,
      ".duel.rb" => "Duel.configure { |c| c.use :rank }\n")
  end
end
