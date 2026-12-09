# frozen_string_literal: true

require_relative "test_helper"

# Whole `duel rank` runs, with their worker processes faked (see
# Duel::Testing::FakeWorkers): each pair's earlier entry is the candidate's, and its
# later the baseline's.
class RankingTest < PluginTest
  cover "Duel::Rank::Ranking*"

  def root = File.join(tmpdir, "tree")

  def rank(**rank) = {"name" => "r", "earlier" => "x", "later" => "y", "limit" => nil, "cpu" => "thread", "cases" => nil}.merge(rank.transform_keys(&:to_s))

  # A pair of +rank+, whose earlier entry takes +earlier+ ns an
  # iteration, and its later 100 µs.
  def pair(workers, name, earlier, **rank)
    workers.benchmark(name, judge: %w[timed], meta: {"rank" => rank(**rank)}) do |side, n, _|
      {"timed" => {"cpu" => n * ((side == "candidate") ? earlier : 100_000)}, "counted" => {}, "heap" => 0}
    end
  end

  def ranked(config: rank_config(root), kind: Duel::Rank::Ranking, **overrides)
    ranking = kind.new(config, settings(**overrides), out: (out = StringIO.new))
    results = elsewhere { ranking.run }
    out = out.string.gsub(/ +\d+\.\ds n=/) { |time| "#{" " * (time.size - 7)}0.0s n=" }
    [results, out.gsub(/^(\d+ pairs? in )\d+s: /) { "#{Regexp.last_match(1)}0s: " }, ranking]
  end

  # A ranking that hasn't run, as if its workers had said that each pair
  # +name+d is judged on its timings alone.
  def unrun(*names, out: StringIO.new)
    Duel::Rank::Ranking.new(rank_config(root), settings, out:).tap do |ranking|
      ranking.instance_variable_set(:@benchmarks, names.to_h { |name| [name, {"judge" => %w[timed]}] })
    end
  end

  def line(name, n, measures, mark: " ") = format("%s %-48s %5.1fs n=%-6d %s", mark, name, 0.0, n, measures)

  # The pairs of one tree (those --filter matches), each worker told its
  # side, and what each rank left out, once. Each pair in order, or too
  # close to call, passes.
  def test_a_ranking
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 90_000)
      pair(workers, "r: y before z", 102_000, earlier: "y", later: "z")
      pair(workers, "s: a before b", 100_000, name: "s", earlier: "a", later: "b")
      workers.records = {"ranks" => {"r" => {"order" => %w[x w y z], "left_out" => {"w" => "it doesn't load here"}},
                                     "s" => {"order" => %w[a b c], "left_out" => {"c" => "no"}}, "t" => {"order" => %w[d e], "left_out" => {"e" => "no"}}}}
      results, out, ranking = ranked(filter: /\Ar:/)

      assert_equal ["r: x before y", "r: y before z"], results.map(&:name)
      assert_equal [
        "Ranking 2 pairs, 1 at a time, in #{root} (out of order: a 99.0% interval for the earlier entry's CPU time over the later's " \
        "above 1.02, over pairs: 3 worker processes of each version are too few for an interval over them, which takes 5)",
        "  r leaves w out: it doesn't load here",
        line("r: x before y", 100, "cpu 0.900 [0.900, 0.900] in order"),
        line("r: y before z", 100, "cpu 1.020 [1.020, 1.020] too close to call"),
        "",
        "2 pairs in 0s: 0 out of order, 0 errors, 1 too close to the limit to settle"
      ], out.lines(chomp: true)
      assert ranking.passed?(results)
      assert_equal [root, root], workers.made.map { |_, base, candidate| base }.uniq + [workers.made.first[2]]
      assert_equal %w[base head], workers.made.map { |label, *, options| options.fetch(:env).fetch("DUEL_SIDE") if label.end_with?("-1") }.compact.sort
      assert(workers.made.all? { |label, *, options| options.fetch(:env).values_at("DUEL_MODE", "DUEL_SIDE") == ["rank", label.split("-").first] })
      assert_equal root, ranking.root
      assert_equal({"r: x before y" => rank, "r: y before z" => rank(earlier: "y", later: "z"),
                    "s: a before b" => rank(name: "s", earlier: "a", later: "b")}, ranking.ranks)
      assert_equal({}, ranking.across)
      assert_equal({"baseline" => RUBY_DESCRIPTION, "candidate" => RUBY_DESCRIPTION}, ranking.rubies)
      assert_includes 0.0..60.0, ranking.seconds
      assert_equal %w[in\ order too\ close\ to\ call], results.map { |r| Duel::Rank::Ranking.verdict(r) }
      refute_empty workers.requests("sample")
      assert_empty workers.requests("profile")
    end
  end

  # A pair whose rank gives no limit has CPU time's (c.measure), where
  # .duel.rb sets one, not the run's, and the run says so.
  def test_cpu_times_limit
    config = rank_config(root)
    config.measure("cpu", floor: 1)
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 90_000)

      assert_includes ranked(config:)[1].lines.first, "above 1.02, ", "the run's, where it changes CPU time but its limit"
    end
    config.measure("cpu", limit: 1.07)
    with_fake_workers do |workers|
      # (As a worker's spec has it, from .duel.rb: see Worker.made.)
      workers.metrics = [Duel::Testing::FakeWorkers::CPU.merge("limit" => 1.07)]
      pair(workers, "r: x before y", 105_000)
      results, out, ranking = ranked(config:)

      assert_includes out.lines.first, "CPU time over the later's above 1.07, "
      assert_equal [["in order", 1.07]], results.map { |r| [Duel::Rank::Ranking.verdict(r), r.timed.fetch("cpu").fetch("limit")] }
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
        "(once more for each too close to call):",
        *[line("r: x before y", 100, "cpu 1.100 [1.100, 1.100] out of order", mark: "!")] * 3,
        "",
        "OUT OF ORDER r: x before y: y is faster than x, in every measurement",
        "  cpu: x 110µs, y 100µs an iteration (1.10x)",
        "2 pairs in 0s: 1 out of order, 0 errors, 0 too close to the limit to settle"
      ], out.lines(chomp: true).drop(1)
      refute ranking.passed?(results)
      assert_equal ["out of order", "in order"], results.map { |r| Duel::Rank::Ranking.verdict(r) }
      assert_equal [["cpu"], 3], [results.first.regressed, results.first.confirmations.size]
    end
  end

  # A pair out of order that the run reached its time limit before it
  # measured again says it was slower in every measurement so far, and
  # in how many: it fails, as a regression cut short does.
  def test_a_pair_out_of_order_cut_short
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 110_000)
      results, out, ranking = ranked(confirm_gap: 1e9)

      assert_includes out, "\nOUT OF ORDER r: x before y: y is faster than x, in every measurement so far " \
        "(1 measurement: the run reached its time limit)\n  cpu: x 110µs, y 100µs an iteration (1.10x)\n"
      refute ranking.passed?(results)
      assert_equal ["r: x before y"], ranking.cut_short.fetch("unconfirmed")
      results.first.confirmations << Duel::Result.new("r: x before y")

      assert_equal "in every measurement so far (2 measurements: the run reached its time limit)", ranking.send(:every, results.first)
      assert_equal "in every measurement", ranking.send(:every, Duel::Result.new("r: y before z")), "measured as often as usual"
    end
  end

  # A rank's own limit is the one its pairs are judged against, and the
  # run says it: the one they share, or each rank's.
  def test_a_ranks_limit
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 110_000, limit: 1.2)
      results, out, = ranked

      assert_includes out, line("r: x before y", 100, "cpu 1.100 [1.100, 1.100] in order")
      assert_includes out.lines.first, "over the later's above 1.2, "
      assert_equal [1.2, "same"], results.first.timed.fetch("cpu").values_at("limit", "verdict")
      pair(workers, "s: a before b", 100_000, name: "s", earlier: "a", later: "b")
      pair(workers, "t: a before b", 100_000, name: "t", earlier: "a", later: "b", limit: 1.2)

      assert_includes ranked[1].lines.first, "over the later's above its rank's limit (r: 1.2, s: 1.02, t: 1.2), "
      pair(workers, "r: x before y", 110_000)
      pair(workers, "t: a before b", 100_000, name: "t", earlier: "a", later: "b")

      assert_includes ranked[1].lines.first, "over the later's above 1.02, ", "each rank's, but the same"
    end
  end

  # What a rank left out is said where a pair of it is ranked, though
  # --filter doesn't match its name. A long pair's name widens the
  # column.
  def test_left_out_where_a_pair_is_ranked
    with_fake_workers do |workers|
      long = "a rank with a long name: an entry before another one"
      pair(workers, long, 90_000, name: "a rank with a long name", earlier: "an entry", later: "another one")
      workers.records = {"ranks" => {"a rank with a long name" => {"order" => %w[x y], "left_out" => {"z" => "no"}}}}
      _, out, = ranked(filter: /an entry before/)

      assert_equal "  a rank with a long name leaves z out: no", out.lines[1].chomp
      assert_operator long.size, :>, 48
      assert_equal "  #{long}   0.0s n=", out.lines[2][0, long.size + 12]
      pair(workers, "a rank with a long name: an entry before z", 90_000, name: "a rank with a long name", earlier: "an entry", later: "z")
      pair(workers, "s: p before q", 90_000, name: "s", earlier: "p", later: "q")
      out = ranked(filter: /an entry before|p before/)[1]

      assert_equal "  a rank with a long name leaves z out: no", out.lines[1].chomp, "with a pair of another rank's"
      assert_equal "  #{"a rank with a long name: an entry before z".ljust(long.size)}   0.0s n=", out.lines[3][0, long.size + 12],
        "padded as wide"
    end
  end

  # A rank whose name starts another's ("parse", "parse: json") isn't
  # that one's: what it left out isn't said for the other's pairs.
  def test_left_out_of_its_own_rank_alone
    with_fake_workers do |workers|
      pair(workers, "parse: json: a before b", 90_000, name: "parse: json", earlier: "a", later: "b")
      pair(workers, "parse: c before d", 90_000, name: "parse", earlier: "c", later: "d")
      workers.records = {"ranks" => {"parse" => {"order" => %w[c d], "left_out" => {"z" => "no"}},
                                     "parse: json" => {"order" => %w[a b], "left_out" => {"y" => "nor"}}}}
      out = ranked(filter: /json: a before/)[1]

      assert_equal "  parse: json leaves y out: nor", out.lines[1].chomp
      refute_includes out, "parse leaves z out"
    end
  end

  # A pair's iteration, from a sample of more than one, is long by its
  # share.
  def test_long_by_the_iteration
    ranking = unrun("r")
    result = Duel::Result.new("r").tap do |r|
      r.n = 2
      r.timed["cpu"] = {"verdict" => "same", "baseline" => 250_000_000, "candidate" => 150_000_000}
    end

    assert_equal [[result, 125_000_000.0]], ranking.send(:long, [result]), "the slower entry's"
    result.timed["cpu"] = {"verdict" => "same", "baseline" => 150_000_000, "candidate" => 250_000_000}

    assert_equal [[result, 125_000_000.0]], ranking.send(:long, [result])
    result.timed["cpu"] = {"verdict" => "same", "baseline" => 150_000_000, "candidate" => 200_000_000}

    assert_empty ranking.send(:long, [result]), "0.1s an iteration"
    assert_empty ranking.send(:long, [Duel::Result.new("s")]), "not timed"
    result.timed["cpu"] = {"verdict" => "same", "baseline" => 150_000_000, "candidate" => 250_000_000}
    result.error = "Duel::Failed: couldn't be measured again"

    assert_empty ranking.send(:long, [result]), "an error, whatever it timed"
  end

  # A pair with cases is long by its slowest case (see
  # Worker.mean_of), not by a case's geometric mean, nor by every case's
  # together. Out of order, it's explained by its geometric mean, which
  # its ratio is of.
  def test_long_by_the_slowest_case
    ranking = unrun("r")
    result = Duel::Result.new("r").tap do |r|
      r.n = 1
      r.timed["cpu"] = {"verdict" => "same", "baseline" => 50_000_000, "candidate" => 40_000_000, "longest" => {"baseline" => 200_000_000, "candidate" => 160_000_000}}
    end

    assert_equal [[result, 200_000_000.0]], ranking.send(:long, [result])
    ranking.instance_variable_set(:@benchmarks, {"r" => {"judge" => %w[timed], "meta" => {"rank" => rank(cases: %w[a b])}}})
    result.timed["cpu"].merge!("median" => 1.25, "unit" => "ns")
    result.define_singleton_method(:regressed) { ["cpu"] }

    assert_equal ["cpu: x 40ms, y 50ms an iteration (a case's geometric mean) (1.25x)"], ranking.send(:explanation, result)
  end

  # A rank judges its pairs on CPU time: with it skipped, there's no
  # ranking at all, where every pair would pass unjudged.
  def test_cpu_skipped
    config = rank_config(root)
    config.measure("cpu", skip: true)
    error = assert_raises(Duel::Error) { Duel::Rank::Ranking.new(config, settings, out: StringIO.new).send(:compare_all) }

    assert_equal "duel rank judges each pair on its CPU time, which c.measure(\"cpu\", skip: true) leaves out", error.message
  end

  # With no pair, the run's limit.
  def test_no_pair
    with_fake_workers do |workers|
      workers.records = {"ranks" => {"r" => {"order" => %w[x y], "left_out" => {"y" => "no"}}}}
      results, out, ranking = ranked(filter: /\Ar/)

      assert_empty results
      assert_includes out.lines.first, "Ranking 0 pairs, 1 at a time, in #{root} (out of order: a 99.0% interval for the earlier entry's " \
        "CPU time over the later's above 1.02, "
      assert_equal "  r leaves y out: no", out.lines[1].chomp, "its name matched"
      assert_equal 2, out.lines.size, "no results line: `duel rank` says there's nothing to rank"
      assert_equal [{"rank" => "r", "entry" => "y", "reason" => "no"}], ranking.left_out
    end
  end

  # A pair whose iteration is long (each sample of one takes that long)
  # is said to be, as what to make shorter.
  def test_a_long_iteration
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 150_000_000)
      pair(workers, "r: y before z", 100_000_000, earlier: "y", later: "z")
      workers.benchmark("r: y before z", judge: %w[timed], meta: {"rank" => rank(earlier: "y", later: "z")}) do |_, n, _|
        {"timed" => {"cpu" => n * 100_000_001}, "counted" => {}, "heap" => 0}
      end
      _, out, = ranked

      assert_includes out, "\nLONG r: x before y: an iteration takes 0.15s of CPU time, so a sample (of one) does too, where 10 ms would do: " \
        "make an iteration smaller (fewer inputs, or smaller ones), and the pair settles as surely, sooner\n" \
        "LONG r: y before z: an iteration takes 0.10s of CPU time"
      assert_equal 10, Duel::Rank::Ranking::LONG_ITERATION
    end
  end

  # Long is ten samples' worth, of the length its measuring aims for
  # (see Duel::Measuring#sample_ns): a runner that measures shorter
  # samples finds shorter iterations long, and says so.
  def test_long_by_the_measuring
    measuring = Class.new(Duel::Measuring) { def sample_ns(benchmark) = (benchmark.fetch("judge") == ["timed"]) ? 2_000_000 : 0 }.new
    kind = Class.new(Duel::Rank::Ranking) { define_method(:measuring) { measuring } }
    with_fake_workers do |workers|
      workers.benchmark("r: x before y", judge: %w[timed], meta: {"rank" => rank}) do |_, n, _|
        {"timed" => {"cpu" => n * 20_000_001}, "counted" => {}, "heap" => 0}
      end
      workers.benchmark("r: y before z", judge: %w[timed], meta: {"rank" => rank(earlier: "y", later: "z")}) do |_, n, _|
        {"timed" => {"cpu" => n * 20_000_000}, "counted" => {}, "heap" => 0}
      end
      _, out, = ranked(kind:)

      assert_includes out, "\nLONG r: x before y: an iteration takes 0.02s of CPU time, so a sample (of one) does too, where 2 ms would do: "
      refute_includes out, "LONG r: y before z", "ten samples' worth, no more"
    end
  end

  # A pair with cases is long by its slowest case, and its sample, sized
  # by its quickest, can be of more than one, of every case: said so.
  def test_a_long_iteration_of_cases
    with_fake_workers do |workers|
      workers.benchmark("r: x before y", judge: %w[timed], meta: {"rank" => rank(cases: %w[a b])}) do |_, n, _|
        {"timed" => {"cpu" => n * 1_000_000}, "least" => {"cpu" => n * 500_000}, "longest" => {"cpu" => n * 150_000_000},
         "total" => {"cpu" => n * 150_500_000}, "counted" => {}, "heap" => 0}
      end
      _, out, = ranked

      assert_includes out, "\nLONG r: x before y: an iteration of its slowest case takes 0.15s of CPU time, so a sample (of 6, of every case) " \
        "takes 0.90s at least, where 10 ms would do"
    end
  end

  # A long iteration is said of the measurement the report shows: a pair
  # cleared by another measurement is long by that one's, not the first's.
  def test_a_long_iteration_of_a_cleared_pair
    first = Duel::Result.new("r: x before y").tap do |r|
      r.n = 1
      r.timed["cpu"] = {"verdict" => "slower", "baseline" => 100_000, "candidate" => 2_000_000_000}
    end
    again = Duel::Result.new("r: x before y").tap do |r|
      r.n = 10
      r.timed["cpu"] = {"verdict" => "same", "baseline" => 1_000_000, "candidate" => 2_000_000_000}
    end
    first.confirm(again)
    ranking = unrun("r: x before y")

    assert_equal [[first, 200_000_000.0]], ranking.send(:long, [first]), "the confirmation's 2 s over its n of 10"
  end

  # A cleared pair with cases says its sample as the measurement it's
  # long by does: that one's n, not the first's.
  def test_a_long_iteration_of_a_cleared_pair_with_cases
    first = Duel::Result.new("r: x before y").tap do |r|
      r.n = 40
      r.timed["cpu"] = {"verdict" => "slower", "baseline" => 1, "candidate" => 1, "longest" => {"baseline" => 1, "candidate" => 1}}
    end
    again = Duel::Result.new("r: x before y").tap do |r|
      r.n = 10
      r.timed["cpu"] = {"verdict" => "same", "baseline" => 1, "candidate" => 1,
                        "longest" => {"baseline" => 1_500_000_000, "candidate" => 1_000_000}}
    end
    first.confirm(again)
    ranking = Duel::Rank::Ranking.new(rank_config(root), settings, out: StringIO.new)
    ranking.instance_variable_set(:@ranks, {"r: x before y" => rank(cases: %w[a b])})

    assert_equal "an iteration of its slowest case takes 0.15s of CPU time, so a sample (of 10, of every case) takes 1.50s at least",
      ranking.send(:long_iteration, first, 150_000_000.0)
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
      assert_equal ["error"], results.map { |r| Duel::Rank::Ranking.verdict(r) }
    end
  end

  # A pair whose later entry (the baseline's) can't be set up is broken,
  # as one whose earlier entry can't: an error, not a pair skipped as new.
  def test_an_error_on_the_baseline
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 100_000)
      workers.fail("base-1", "setup", "r: x before y", error: Duel::Failed.new("base-1: LoadError: cannot load such file -- y"))
      results, out, = ranked

      assert_includes out, "ERROR r: x before y: Duel::Failed: base-1: LoadError: cannot load such file -- y\n"
      assert_equal [["error", nil]], results.map { |r| [Duel::Rank::Ranking.verdict(r), r.skipped] }
    end
  end

  # A pair is judged on its CPU time alone (an entry's other timings are
  # no measure of the other's), against its rank's limit, or else CPU
  # time's own, and the baseline is its later entry, so one it can't set
  # up is broken, not new.
  # A ranking's sides are its one tree, twice.
  def test_sides
    ranking = Duel::Rank::Ranking.new(rank_config(root), settings, out: StringIO.new)

    assert_equal [File.expand_path(root)] * 2, ranking.send(:sides).values.map(&:root)
  end

  # Every benchmark `duel rank` measures is a rank's pair: one a plugin's
  # DSL method defined with duel(mode: :rank) fails, saying so, before
  # anything's measured.
  def test_a_benchmark_thats_no_ranks_pair
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 100_000)
      workers.benchmark("probe", judge: %w[timed], meta: {"check" => {}}) { |_, n, _| {"timed" => {"cpu" => n}, "counted" => {}, "heap" => 0} }
      error = assert_raises(Duel::Error) { ranked }

      assert_equal "probe: a benchmark of `duel rank`'s that's no rank's pair (duel(mode: :rank)): define ranks with duel_rank", error.message
      assert_empty workers.requests("sample")
    end
  end

  def test_judging
    judging = Duel::Rank::Ranking::JUDGING
    instructions = Duel::Testing::FakeWorkers::CPU.merge("name" => "instructions", "limit" => 1.5)
    measured = [Duel::Testing::FakeWorkers::CPU.merge("limit" => 1.1), instructions]

    assert_equal [Duel::Testing::FakeWorkers::CPU.merge("limit" => 1.1)], judging.metrics({"meta" => {"rank" => rank}}, measured)
    assert_equal [Duel::Testing::FakeWorkers::CPU.merge("limit" => 1.2)], judging.metrics({"meta" => {"rank" => rank(limit: 1.2)}}, measured)
    assert_equal [Duel::Testing::FakeWorkers::CPU.merge("limit" => 1.1), instructions], measured, "the metrics as they were"
    assert_empty judging.metrics({"meta" => {"rank" => rank}}, [instructions])
    assert_same false, judging.new_on_baseline?({"meta" => {"rank" => rank}}), "as its signature says: false, not nil"
    assert_same judging, Duel::Rank::Ranking.new(rank_config(root), settings, out: StringIO.new).send(:judging)
  end

  # A ranking past its time limit measures nothing more: what it didn't
  # measure is an error, and it says why.
  def test_cut_short
    with_fake_workers do |workers|
      pair(workers, "r: x before y", 100_000)
      results, out, ranking = ranked(time_limit: -1.0)

      assert_equal ["error"], results.map { |r| Duel::Rank::Ranking.verdict(r) }
      assert_includes out, "\nTIME LIMIT: the run measured for longer than -1s, --time-limit: 1 pair not measured. " \
        "Raise --time-limit, or make the slowest pairs quicker to settle\n"
      assert_equal({"unmeasured" => ["r: x before y"], "unconfirmed" => [], "across" => false, "unimproved" => []}, ranking.cut_short)
    end
  end

  # A pair's verdict, from every measurement: one that looked out of
  # order and was cleared in another is in order, and one whose CPU time
  # wasn't judged (too little to time) is said to be.
  def test_verdict
    result = Duel::Result.new("r")

    assert_equal "not timed", Duel::Rank::Ranking.verdict(result)
    result.timed["cpu"] = {"verdict" => "slower"}

    assert_equal "out of order", Duel::Rank::Ranking.verdict(result)
    again = Duel::Result.new("r").tap { |r| r.timed["cpu"] = {"verdict" => "same"} }
    result.confirm(again)

    assert_equal "in order", Duel::Rank::Ranking.verdict(result)
    assert Duel::Rank::Ranking.cleared?(result)
    assert_same again, Duel::Rank::Ranking.shown(result), "the measurement that cleared it"
    result.timed["cpu"] = {"verdict" => "faster"}

    assert_equal "in order", Duel::Rank::Ranking.verdict(result)
    result.timed["cpu"] = {"verdict" => "unsettled"}

    assert_equal "too close to call", Duel::Rank::Ranking.verdict(result)
    result.error = "oops"

    assert_equal "error", Duel::Rank::Ranking.verdict(result)
    assert_equal({"slower" => "out of order", "unsettled" => "too close to call"}, Duel::Rank::Ranking::VERDICTS)
  end

  # The measurement a pair cleared shows is the one that cleared it, the
  # last: one that confirmed it first doesn't. And one too close to call
  # once the close calls are used up clears it, too close to call.
  def test_cleared_by_a_later_measurement
    result = Duel::Result.new("r").tap { |r| r.timed["cpu"] = {"verdict" => "slower"} }
    confirmed = Duel::Result.new("r").tap { |r| r.timed["cpu"] = {"verdict" => "slower"} }
    result.confirm(confirmed)

    refute Duel::Rank::Ranking.cleared?(result), "confirmed so far"
    assert_same result, Duel::Rank::Ranking.shown(result)
    again = Duel::Result.new("r").tap { |r| r.timed["cpu"] = {"verdict" => "faster"} }
    result.confirm(again)

    assert Duel::Rank::Ranking.cleared?(result)
    assert_same again, Duel::Rank::Ranking.shown(result)
    close = Duel::Result.new("r").tap { |r| r.timed["cpu"] = {"verdict" => "slower"} }

    Duel::Runner::CONFIRM.times do
      assert close.confirm(Duel::Result.new("r").tap { |r| r.timed["cpu"] = {"verdict" => "unsettled"} }), "a close call"
    end
    unsettled = Duel::Result.new("r").tap { |r| r.timed["cpu"] = {"verdict" => "unsettled"} }
    close.confirm(unsettled)

    assert_same unsettled, Duel::Rank::Ranking.shown(close)
    assert_equal "too close to call", Duel::Rank::Ranking.verdict(close), "where the first measurement was slower"
  end

  # The run's count of pairs too close to call is the report's: one that
  # looked out of order, and that a measurement too close to call
  # cleared, is too close to call, as that measurement says.
  def test_too_close_to_call_as_the_report_says
    ranking = unrun("r", out: (out = StringIO.new))
    timed = ->(verdict) { Duel::Result.new("r").tap { |r| (r.n = 1) && (r.timed["cpu"] = {"verdict" => verdict, "baseline" => 1, "candidate" => 1}) } }
    close = timed.call("slower")
    (Duel::Runner::CONFIRM + 1).times { close.confirm(timed.call("unsettled")) }
    cleared = timed.call("slower").tap { |r| r.confirm(timed.call("same")) }
    results = [close, cleared, timed.call("unsettled")]
    ranking.send(:report, results, 0)

    assert_equal ["too close to call", "in order", "too close to call"], results.map { |r| Duel::Rank::Ranking.verdict(r) }
    assert_equal "3 pairs in 0s: 0 out of order, 0 errors, 2 too close to the limit to settle", out.string.lines(chomp: true).last
  end

  # Only a pair that looked out of order, and isn't, nor failed, is
  # cleared.
  def test_not_cleared
    result = Duel::Result.new("r").tap { |r| r.timed["cpu"] = {"verdict" => "slower"} }

    refute Duel::Rank::Ranking.cleared?(result), "measured once"
    result.error = "oops"

    refute Duel::Rank::Ranking.cleared?(result), "failed"
    refute Duel::Rank::Ranking.cleared?(Duel::Result.new("r").tap { |r| r.timed["cpu"] = {"verdict" => "same"} }), "not worse"
  end

  # --candidate's tree, where it's given, expanded.
  def test_the_tree
    ranking = Duel::Rank::Ranking.new(rank_config(root), settings(candidate_dir: "other"), out: StringIO.new)

    assert_equal File.expand_path("other"), ranking.root
    assert_equal [File.expand_path("other")] * 2, ranking.send(:sides).values.map(&:root), "both sides"
    assert_equal root, Duel::Rank::Ranking.new(rank_config(root), settings, out: StringIO.new).root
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
