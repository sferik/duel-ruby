# frozen_string_literal: true

require_relative "test_helper"
require "duel/rank_report"

# A `duel rank` run's report (see Duel::RankReport), in Markdown and as
# JSON, from results made by hand.
class RankReportTest < DuelTest
  cover "Duel::RankReport*"

  def root = File.join(tmpdir, "tree")

  # A ranking that ran (on +ruby+, for +seconds+), of the pairs +ranks+
  # names ({pair => [rank, earlier, later, clock]}, the thread's CPU time
  # where it names no clock).
  def ranking(ranks, ruby: "ruby 4.0", seconds: 1.5, unmeasured: [], left_out: [])
    Duel::Ranking.new(Duel::Config.new(root), settings, out: StringIO.new).tap do |r|
      benchmarks = ranks.to_h do |pair, (rank, earlier, later, clock)|
        [pair, {"rank" => {"name" => rank, "earlier" => earlier, "later" => later, "limit" => nil, "cpu" => clock || "thread", "cases" => nil}}]
      end
      r.instance_variable_set(:@benchmarks, benchmarks.merge("plain" => {"rank" => nil}))
      r.instance_variable_set(:@rubies, {"baseline" => ruby, "candidate" => ruby})
      r.instance_variable_set(:@seconds, seconds)
      r.instance_variable_set(:@unmeasured, unmeasured)
      r.instance_variable_set(:@left_out, left_out)
    end
  end

  # A pair's result made by hand, of 4 iterations a sample: its CPU
  # time's +verdict+ (and a ratio of 1.1, its earlier entry's 1100 ns
  # over its later's 1000), confirmed +confirmations+ times, or +error+.
  def result(name, verdict = "same", confirmations: 0, error: nil, processes: 3)
    Duel::Result.new(name).tap do |r|
      r.n = 4
      r.seconds = 0.5
      r.error = error
      next if error

      r.timed["cpu"] = {"median" => 1.1, "interval" => [1.05, 1.15], "verdict" => verdict, "baseline" => 4000, "candidate" => 4400,
                        "unit" => "ns", "plural" => "ns", "limit" => 1.02, "pairs" => 20, "processes" => processes}.compact
      confirmations.times { r.confirm(result(name, verdict)) }
    end
  end

  RANKS = {"r: a before b" => ["r", "a", "b"], "r: b before c" => ["r", "b", "c"], "s: `x` before y" => ["s", "`x`", "y", "process"]}.freeze

  def test_a_ranking_that_passed
    results = [result("r: a before b", "same"), result("r: b before c", "unsettled"), result("s: `x` before y", "faster")]
    report = Duel::RankReport.new(ranking(RANKS), results, settings: settings, exit: 0)

    assert_predicate report, :passed?
    assert_equal <<~MARKDOWN, report.markdown
      ### 🟢 Duel: no pair out of order

      Ranked `#{root}` on `ruby 4.0`.

      | Pair | Verdict | CPU time, earlier over later |
      |---|---|---|
      | `r`: `a` before `b` | in order | 1.100 [1.050, 1.150], limit 1.02 |
      | `r`: `b` before `c` | too close to call | 1.100 [1.050, 1.150], limit 1.02 |
      | `s`: `` `x` `` before `y` | in order | 1.100 [1.050, 1.150], limit 1.02 |
    MARKDOWN
    cpu = {"ratio" => 1.1, "interval" => [1.05, 1.15], "limit" => 1.02, "pairs" => 20, "processes" => 3, "verdict" => "same",
           "earlier" => 1100.0, "later" => 1000.0, "unit" => "ns"}

    assert_equal({
      "schema" => 2, "duel_version" => Duel::VERSION, "status" => "passed", "exit" => 0, "passed_anyway" => nil, "message" => nil,
      "settings" => {"confidence" => 0.99, "limit" => 1.02, "filter" => "", "jobs" => 1, "processes" => 3, "timeout" => Duel::TIMEOUT,
                     "time_limit" => 1800.0, "warm" => 0.0, "force" => false},
      "kind" => "rank", "seconds" => 1.5, "root" => root, "ruby" => "ruby 4.0",
      "pairs" => [
        {"name" => "r: a before b", "rank" => "r", "earlier" => "a", "later" => "b", "clock" => "thread", "verdict" => "in_order", "passed" => true,
         "iterations" => 4, "seconds" => 0.5, "confirmations" => 0, "cpu" => cpu, "error" => nil},
        {"name" => "r: b before c", "rank" => "r", "earlier" => "b", "later" => "c", "clock" => "thread", "verdict" => "unsettled", "passed" => true,
         "iterations" => 4, "seconds" => 0.5, "confirmations" => 0, "cpu" => cpu.merge("verdict" => "unsettled"), "error" => nil},
        {"name" => "s: `x` before y", "rank" => "s", "earlier" => "`x`", "later" => "y", "clock" => "process", "verdict" => "in_order", "passed" => true,
         "iterations" => 4, "seconds" => 0.5, "confirmations" => 0, "cpu" => cpu.merge("verdict" => "faster"), "error" => nil}
      ],
      "left_out" => [],
      "cut_short" => nil
    }, report.to_h)
  end

  # A name with a pipe or a line break stays in its own cell.
  def test_names_in_a_tables_cells
    ranks = {"p|q: a|b before c" => ["p|q", "a|b", "c\nd"]}
    report = Duel::RankReport.new(ranking(ranks), [result("p|q: a|b before c")], settings: settings, exit: 0)

    assert_includes report.markdown, "| `p\\|q`: `a\\|b` before `c d` | in order |"
  end

  # What fails stands out: a pair out of order, or an error (its first
  # line), and a pair not timed has no CPU time.
  def test_a_ranking_that_failed
    results = [result("r: a before b", "slower", confirmations: 3, processes: nil), result("r: b before c", error: "Duel::Failed: <oops>\n  more"),
      result("s: `x` before y").tap { |r| r.timed.clear }]
    left_out = [{"rank" => "r", "entry" => "d", "reason" => "LoadError: <no d>"}, {"rank" => "s", "entry" => "z", "reason" => "no"}]
    report = Duel::RankReport.new(ranking(RANKS, unmeasured: ["t: p before q"], left_out:), results, settings: settings, exit: 1)

    refute_predicate report, :passed?
    assert_equal <<~MARKDOWN, report.markdown
      ### 🔻 Duel: 1 pair out of order, 1 error

      Ranked `#{root}` on `ruby 4.0`.

      **Time limit:** the run measured for longer than 1800s, --time-limit: 1 pair not measured. Raise --time-limit, or make the slowest pairs quicker to settle

      - `r` leaves `d` out: LoadError: \\<no d\\>
      - `s` leaves `z` out: no

      | Pair | Verdict | CPU time, earlier over later |
      |---|---|---|
      | `r`: `a` before `b` | **out of order** | 1.100 [1.050, 1.150], limit 1.02 |
      | `r`: `b` before `c` | **error** | Duel::Failed: \\<oops\\> |
      | `s`: `` `x` `` before `y` | not timed |  |
    MARKDOWN
    json = report.to_h

    assert_equal ["failed", 1], json.values_at("status", "exit")
    assert_equal [%w[out_of_order false 3], ["error", "false", "0"], %w[not_timed true 0]],
      json.fetch("pairs").map { |pair| pair.values_at("verdict", "passed", "confirmations").map(&:to_s) }
    assert_equal [[nil, "Duel::Failed: <oops>\n  more"], [nil, nil]], json.fetch("pairs").drop(1).map { |pair| pair.values_at("cpu", "error") }
    assert_nil json.fetch("pairs").first.fetch("cpu").fetch("processes"), "over pairs"
    assert_equal({"unmeasured" => ["t: p before q"], "unconfirmed" => [], "across" => false, "unimproved" => []}, json.fetch("cut_short"))
    assert_equal left_out, json.fetch("left_out")
    assert_equal "### 🔻 Duel: 2 pairs out of order\n",
      Duel::RankReport.new(ranking(RANKS), Array.new(2) { result("r: a before b", "slower") }, settings: settings, exit: 1).markdown.lines.first
    assert_equal "### 🔻 Duel: 1 error\n", Duel::RankReport.new(ranking(RANKS), results[1, 1], settings: settings, exit: 1).markdown.lines.first
  end

  # A run that didn't rank.
  # A pair with cases gives each entry's CPU time for an iteration of a
  # case, the cases' geometric mean, which the ratio is of, not the
  # slowest case's.
  def test_cpu_of_cases_by_their_geometric_mean
    result = result("r: a before b")
    result.timed["cpu"]["longest"] = {"baseline" => 12_000, "candidate" => 13_200}
    report = Duel::RankReport.new(ranking(RANKS), [result], settings: settings, exit: 0)

    assert_equal [1100.0, 1000.0], report.send(:cpu, result).values_at("earlier", "later")
  end

  # A pair that looked out of order, and was cleared when measured
  # again, shows the measurement that cleared it (its iterations and
  # seconds too), and says so.
  def test_cleared
    result = result("r: a before b", "slower")
    again = result("r: a before b", "same").tap do |r|
      r.n = 8
      r.seconds = 2.0
      r.timed["cpu"].merge!("median" => 1.0, "interval" => [0.98, 1.01], "baseline" => 8000, "candidate" => 8000)
    end
    result.confirm(again)
    report = Duel::RankReport.new(ranking(RANKS), [result], settings: settings, exit: 0)

    assert_includes report.markdown, "| `r`: `a` before `b` | in order (measured again) | 1.000 [0.980, 1.010], limit 1.02 |"
    pair = report.to_h.fetch("pairs").first

    assert_equal [8, 2.0, 1.0, 1000.0, "same"],
      [*pair.values_at("iterations", "seconds"), *pair.fetch("cpu").values_at("ratio", "earlier", "verdict")]
  end

  def test_note
    assert_equal({"schema" => 2, "duel_version" => Duel::VERSION, "status" => "error", "exit" => 2, "passed_anyway" => nil,
                  "message" => "duel: oops", "settings" => Duel::JSONReport.head("x", 0, nil, nil, settings).fetch("settings"), "kind" => "rank",
                  "seconds" => nil, "root" => nil, "ruby" => nil, "pairs" => [], "left_out" => [], "cut_short" => nil},
      Duel::RankReport.note("error", 2, "duel: oops", settings))
    left_out = [{"rank" => "r", "entry" => "y", "reason" => "no"}]

    assert_equal left_out, Duel::RankReport.note("nothing_to_compare", 0, "duel: none", settings, left_out).fetch("left_out")
  end
end
