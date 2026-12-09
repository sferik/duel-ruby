# frozen_string_literal: true

require_relative "test_helper"

# duel_rank (Duel::Rank::DSL), as files of ranks call it.
class DSLTest < PluginTest
  cover "Duel::Rank::DSL*"
  cover "Duel::Rank.configure"

  # (The configuration of a project that uses the plugin, as a worker's
  # is, which a rank's files are said to be of.)
  def setup
    super
    Duel.config = rank_config(tmpdir)
  end

  def in_file(file, code) = Object.new.extend(Duel::DSL).instance_eval(code, file)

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
    assert_equal Duel::Definition.new("parse: ox before libxml", %i[timed], __FILE__, body, hooks, nil, {"rank" => rank}, "libxml", nil, :thread, true), first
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
    assert_equal %i[timed], Duel::Rank::JUDGE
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

    assert_equal [["<a/>", "<b/>"], %w[small big]], [r.inputs, r.meta.fetch("rank").fetch("cases")]
    assert_equal [%w[x y z], %w[1 2 3]], [s.inputs, s.meta.fetch("rank").fetch("cases")]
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
      assert_equal ["u: a before b"], Duel.benchmarks.keys.grep(/\Au:/), "none of its pairs, not those before the one taken"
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
end
