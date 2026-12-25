# frozen_string_literal: true

require_relative "test_helper"

# The files that a run is given, with --file.
class GivenFilesTest < DuelTest
  cover "Duel::GivenFiles*"
  cover "Duel::CLI.file"

  Given = Duel::GivenFiles

  def file(name, text = "puts 1\n")
    path = File.join(tmpdir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    path
  end

  def config = Duel::Config.new(tmpdir)

  DEFINING = ["duel('a') { 1 }", "duel 'a' do\nend", "self.duel('a') { 1 }", "[1].each { |n| duel(n) { 1 } }", "duel_process 'a', 'ls'",
    "duel_rank('a') { 1 }", "⚔️ 'a' do\nend", "⚔('a') { 1 }"].freeze

  SCRIPTS = ["puts 1", "# duel('a') { 1 }", "game.duel('a')", "require 'duel/x'", "dueling('a')", "xduel('a')", "a_duel('a')", "def a = 1\n", ""].freeze

  def test_a_file_that_defines_something
    DEFINING.each { |text| assert_same true, Given.defines?(file("a.rb", text)), text }
    SCRIPTS.each { |text| assert_same false, Given.defines?(file("a.rb", text)), text }
  end

  # By what it calls, not what its text says, where Prism loads.
  def test_text_that_looks_like_a_call
    path = file("a.rb", "x = <<~RUBY\n  duel('a') { 1 }\nRUBY\n")

    assert_same !Duel::Config.prism?, Given.defines?(path)
    stub(Duel::Config, :prism?, -> { false }) { assert_same true, Given.defines?(path) }
  end

  # By its text, bytes that aren't UTF-8 and all.
  def test_without_prism
    stub(Duel::Config, :prism?, -> { false }) do
      DEFINING.each { |text| assert_same true, Given.defines?(file("a.rb", "x = 1\n#{text}")), text }
      (SCRIPTS + ["'\xFF'", "duel!", "duel?", "duel-x"]).each { |text| assert_same false, Given.defines?(file("a.rb", text)), text }
      was, verbose = Encoding.default_external, $VERBOSE
      begin
        $VERBOSE = nil
        Encoding.default_external = Encoding::US_ASCII

        assert_same true, Given.defines?(file("a.rb", "⚔️ 'a' do\nend")), "whatever the locale"
      ensure
        Encoding.default_external = was
        $VERBOSE = verbose
      end
    end
  end

  def test_what_a_worker_is_told
    bench, script, named = file("a b.rb", "duel('a') { 1 }"), file("s.rb"), file("duel/c_duel.rb", "require_relative 'all'")
    told = Given.environment([bench, script, named], config, :duel)

    assert_equal({"DUEL_FILES" => "file:#{bench}\nscript:#{script}\nfile:#{named}"}, told)
    assert_equal [script], Given.scripts(told)
  end

  # A command that measures no script fails on one.
  def test_for_a_plugin
    ranks = config.tap { |c| c.mode(:rank, files: "*_rank.rb") }
    rank, named, script = file("r.rb", "duel_rank('a') { 1 }"), file("a_rank.rb"), file("s.rb")

    assert_equal "file:#{rank}\nfile:#{named}", Given.environment([rank, named], ranks, :rank).fetch("DUEL_FILES")
    error = assert_raises(Duel::Error) { Given.environment([rank, script, file("z.rb")], ranks, :rank) }

    assert_equal "s.rb defines nothing for `duel rank` to run (--file)", error.message
    error = assert_raises(Duel::Error) { Given.environment([], ranks, :rank, code: ["1"]) }

    assert_equal "`duel rank` runs no benchmark of code it's given (-e)", error.message
  end

  def test_a_workers_files
    named = file("duel/c_duel.rb")

    assert_equal [named], Given.load(config)
    assert_empty Duel.benchmarks
    bench, script = file("b.rb"), file("in/s.rb")

    assert_equal [bench], Given.load(config, {"DUEL_FILES" => "file:#{bench}\nscript:#{script}\nscript:/else/s.rb"})
    assert_equal ["in/s.rb (whole process)", "/else/s.rb (whole process)"], Duel.benchmarks.keys
    defined = Duel.benchmarks.fetch("in/s.rb (whole process)")

    assert_equal({"name" => "in/s.rb (whole process)", "judge" => %w[timed peak_memory], "meta" => {}, "file" => script,
                  "process" => {"command" => nil, "code" => nil, "runs" => nil, "reported" => false, "script" => script}}, defined.to_h)
    assert_equal [script, {}], [defined.file, defined.hooks]
  ensure
    Duel.benchmarks.clear
  end

  # Code is the body of a benchmark, called for it, that top-level code has.
  def test_code
    code = ["[self, __FILE__, __LINE__] # é", "1 +\n  1"]
    told = Given.environment([file("b.rb", "duel('a') { 1 }")], config, :duel, code:)

    assert_equal %w[file code code], told.fetch("DUEL_FILES").lines.map { |line| line[/\A\w+/] }
    assert_empty Given.scripts(told)
    load = Given.load(config, told)

    assert_equal ["-e #{code[0]}", "-e #{code[1]}"], load.drop(1)
    # (Not the DSL itself, which main would keep: see WorkerTest.)
    main = TOPLEVEL_BINDING.receiver
    main.define_singleton_method(:duel) { |name, &body| DuelTest::DSL.duel(name, &body) }
    load.each { |each| Given.run(each) }
    loaded = Duel.benchmarks.delete("a")

    # (JRuby has a loaded file's real path.)
    assert_equal File.realpath(load.first), File.realpath(loaded.file)
    first, second = Duel.benchmarks.values

    assert_equal ["[self, __FILE__, __LINE__] # é", "1 + 1"], Duel.benchmarks.keys
    assert_equal [main, "-e", 1], first.body.call
    assert_equal [2, "-e"], [second.body.call, second.file]
  ensure
    main&.singleton_class&.remove_method(:duel)
    Duel.benchmarks.clear
  end

  # As much of the code as fits, with a number where that name is taken.
  def test_what_code_is_called
    long = "#{"a" * 44} b"

    assert_equal ["x y", "#{long}cd", "#{long[0, 45]}..."], ["x\n  y", "#{long}cd", "#{long}cde"].map { |code| Given.send(:called, code) }
    names = Array.new(3) { Given.send(:called, "x").tap { |name| Duel.benchmarks[name] = nil } }

    assert_equal ["x", "x (2)", "x (3)"], names
  ensure
    Duel.benchmarks.clear
  end

  def test_by_its_whole_path
    file("a.rb")
    Dir.chdir(tmpdir) do
      assert_equal File.join(Dir.pwd, "a.rb"), Duel::CLI.file("./a.rb")
      assert_equal "invalid argument: b.rb (no such file)", assert_raises(OptionParser::InvalidArgument) { Duel::CLI.file("b.rb") }.message
    end
    assert_raises(OptionParser::InvalidArgument) { Duel::CLI.file(tmpdir) }
  end
end
