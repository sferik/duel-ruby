# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/fake_workers"

# Whole `duel rank` runs, with their worker processes faked (see
# FakeWorkers): each pair's earlier entry is the candidate's, and its
# later the baseline's.
class RankingTest < DuelTest
  cover "Duel::Ranking*"

  def root = File.join(tmpdir, "tree")

  def rank(**rank) = {"name" => "r", "earlier" => "x", "later" => "y", "limit" => nil, "cpu" => "thread"}.merge(rank.transform_keys(&:to_s))

  # A pair of +rank+, whose earlier entry takes +earlier+ ns an
  # iteration, and its later 100 µs.
  def pair(workers, name, earlier, **rank)
    workers.benchmark(name, rank: rank(**rank)) do |side, n, _|
      {"timed" => {"cpu" => n * ((side == "candidate") ? earlier : 100_000)}, "counted" => {}, "heap" => 0}
    end
  end

  def ranked(config: Duel::Config.new(root), **overrides)
    ranking = Duel::Ranking.new(config, settings(**overrides), out: (out = StringIO.new))
    results = elsewhere { ranking.run }
    out = out.string.gsub(/ +\d+\.\ds n=/) { |time| "#{" " * (time.size - 7)}0.0s n=" }
    [results, out.gsub(/^(\d+ pairs? in )\d+s: /) { "#{Regexp.last_match(1)}0s: " }, ranking]
  end

  def line(name, n, measures, mark: " ") = format("%s %-48s %5.1fs n=%-6d %s", mark, name, 0.0, n, measures)

  # Only the ranks' pairs, of one tree, each worker told its side; each
  # in order, or too close to call, passes.
  def test_a_ranking
    with_fake_workers do |workers|
      workers.benchmark("plain")
      pair(workers, "r: x before y", 90_000)
      pair(workers, "r: y before z", 102_000, earlier: "y", later: "z")
      pair(workers, "s: a before b", 100_000, name: "s", earlier: "a", later: "b")
      results, out, ranking = ranked(filter: /\A(r:|plain)/)

      assert_equal ["r: x before y", "r: y before z"], results.map(&:name)
      assert_equal [
        "Ranking 2 pairs, 1 at a time, in #{root} (out of order: a 99.0% interval for the earlier entry's CPU time over the later's " \
        "above 1.02, or its rank's limit, over pairs: 3 worker processes of each version are too few for an interval over them, " \
        "which takes 5)",
        line("r: x before y", 200, "cpu 0.900 [0.900, 0.900] in order"),
        line("r: y before z", 100, "cpu 1.020 [1.020, 1.020] too close to call"),
        "",
        "2 pairs in 0s: 0 out of order, 0 errors, 1 too close to the limit to settle"
      ], out.lines(chomp: true)
      assert ranking.passed?(results)
      assert_equal [root, root], workers.made.map { |_, base, candidate| base }.uniq + [workers.made.first[2]]
      assert_equal %w[base head], workers.made.map { |label, *, options| options.fetch(:env).fetch("DUEL_RANK_SIDE") if label.end_with?("-1") }.compact.sort
      assert(workers.made.all? { |label, *, options| options.fetch(:env).fetch("DUEL_RANK_SIDE") == label.split("-").first })
      assert_equal root, ranking.root
      assert_equal({"r: x before y" => rank, "r: y before z" => rank(earlier: "y", later: "z"),
                    "s: a before b" => rank(name: "s", earlier: "a", later: "b")}, ranking.ranks)
      assert_equal({}, ranking.across)
      assert_equal({"baseline" => RUBY_DESCRIPTION, "candidate" => RUBY_DESCRIPTION}, ranking.rubies)
      assert_includes 0.0..60.0, ranking.seconds
      assert_equal %w[in\ order too\ close\ to\ call], results.map { |r| Duel::Ranking.verdict(r) }
      refute_empty workers.requests("sample")
      assert_empty workers.requests("profile")
    end
  end

  # A pair whose rank gives no limit has CPU time's (c.measure), where
  # .duel.rb sets one, not the run's, and the run says so.
  def test_cpu_times_limit
    config = Duel::Config.new(root)
    config.measure("cpu", floor: 1)
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 90_000)

      assert_includes ranked(config:)[1].lines.first, "above 1.02, or its rank's limit, ", "the run's, where it changes CPU time but its limit"
    end
    config.measure("cpu", limit: 1.07)
    with_fake_workers do |workers|
      # (As a worker's spec has it, from .duel.rb: see Worker.made.)
      workers.metrics = [FakeWorkers::CPU.merge("limit" => 1.07)]
      pair(workers, "r: x before y", 105_000)
      results, out, ranking = ranked(config:)

      assert_includes out.lines.first, "CPU time over the later's above 1.07, or its rank's limit, "
      assert_equal [["in order", 1.07]], results.map { |r| [Duel::Ranking.verdict(r), r.timed.fetch("cpu").fetch("limit")] }
      assert ranking.passed?(results)
    end
  end

  # A pair whose earlier entry is slower, in every measurement, is out
  # of order, as a regression is, and fails, saying by how much.
  def test_a_pair_out_of_order
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 110_000)
      pair(workers, "r: y before z", 100_000, earlier: "y", later: "z")
      results, out, ranking = ranked

      assert_equal [
        line("r: x before y", 100, "cpu 1.100 [1.100, 1.100] out of order", mark: "!"),
        line("r: y before z", 100, "cpu 1.000 [1.000, 1.000] in order"),
        "",
        "Measuring 1 pair that looked out of order again, in fresh processes, each 0s or more after the last, up to 3 times each " \
        "(4 if what's slower differs, and once more for each too close to call):",
        *[line("r: x before y", 100, "cpu 1.100 [1.100, 1.100] out of order", mark: "!")] * 3,
        "",
        "OUT OF ORDER r: x before y: y is faster than x, in every measurement",
        "  cpu: x 110µs, y 100µs an iteration (1.10x)",
        "2 pairs in 0s: 1 out of order, 0 errors, 0 too close to the limit to settle"
      ], out.lines(chomp: true).drop(1)
      refute ranking.passed?(results)
      assert_equal ["out of order", "in order"], results.map { |r| Duel::Ranking.verdict(r) }
      assert_equal [["cpu"], 3], [results.first.regressed, results.first.confirmations.size]
    end
  end

  # A rank's own limit is the one its pairs are judged against.
  def test_a_ranks_limit
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 110_000, limit: 1.2)
      results, out, = ranked

      assert_includes out, line("r: x before y", 100, "cpu 1.100 [1.100, 1.100] in order")
      assert_equal [1.2, "same"], results.first.timed.fetch("cpu").values_at("limit", "verdict")
    end
  end

  # A pair that fails is an error: the run fails, and says why.
  def test_an_error
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 100_000)
      workers.fail("head-1", "setup", "r: x before y", error: Duel::Failed.new("head-1: LoadError: cannot load such file -- x"))
      results, out, ranking = ranked

      assert_equal ["  #{"r: x before y".ljust(48)} error", "", "ERROR r: x before y: Duel::Failed: head-1: LoadError: cannot load such file -- x",
        "1 pair in 0s: 0 out of order, 1 error, 0 too close to the limit to settle"], out.lines(chomp: true).drop(1)
      refute ranking.passed?(results)
      assert_equal ["error"], results.map { |r| Duel::Ranking.verdict(r) }
    end
  end

  # A ranking past its time limit measures nothing more: what it didn't
  # measure is an error, and it says why.
  def test_cut_short
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 100_000)
      results, out, ranking = ranked(time_limit: -1.0)

      assert_equal ["error"], results.map { |r| Duel::Ranking.verdict(r) }
      assert_includes out, "\nTIME LIMIT: the run measured for longer than -1s, --time-limit: 1 benchmark not measured. "
      assert_equal({"unmeasured" => ["r: x before y"], "unconfirmed" => [], "across" => false, "unimproved" => []}, ranking.cut_short)
    end
  end

  # A pair's verdict, from every measurement: one that looked out of
  # order and was cleared in another is in order, and one whose CPU time
  # wasn't judged (too little to time) is said to be.
  def test_verdict
    result = Duel::Result.new("r")

    assert_equal "not timed", Duel::Ranking.verdict(result)
    result.timed["cpu"] = {"verdict" => "slower"}

    assert_equal "out of order", Duel::Ranking.verdict(result)
    result.confirm(Duel::Result.new("r").tap { |again| again.timed["cpu"] = {"verdict" => "same"} })

    assert_equal "in order", Duel::Ranking.verdict(result)
    result.timed["cpu"] = {"verdict" => "faster"}

    assert_equal "in order", Duel::Ranking.verdict(result)
    result.timed["cpu"] = {"verdict" => "unsettled"}

    assert_equal "too close to call", Duel::Ranking.verdict(result)
    result.error = "oops"

    assert_equal "error", Duel::Ranking.verdict(result)
    assert_equal({"slower" => "out of order", "unsettled" => "too close to call"}, Duel::Ranking::VERDICTS)
  end

  # --candidate's tree, where it's given, expanded.
  def test_the_tree
    ranking = Duel::Ranking.new(Duel::Config.new(root), settings(candidate_dir: "other"), out: StringIO.new)

    assert_equal File.expand_path("other"), ranking.root
    assert_equal root, Duel::Ranking.new(Duel::Config.new(root), settings, out: StringIO.new).root
  end

  # Its workers fit in the memory available, as a comparison's do.
  def test_fits_the_memory
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 90_000)
      readings = [16 << 30, 15 << 30]
      run = stub(Duel::Memory, :available, -> { readings.shift }) { ranked(jobs: 2, processes: 8, fit: %i[jobs processes]) }

      assert_equal "A worker of each version takes 1.0 GB, with its resources, of 16.0 GB available, so to fit: 1 benchmark at a time (not 2)",
        run[1].lines.first.chomp
    end
  end
end
