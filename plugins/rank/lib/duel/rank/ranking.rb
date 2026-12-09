# frozen_string_literal: true

require "duel/runner"

module Duel
  module Rank
    # `duel rank`: measures each pair of every rank (see DSL#duel_rank) in
    # one tree, as `duel` measures a benchmark on two versions, with the
    # pair's later entry as the baseline and its earlier entry as the
    # candidate. A pair whose earlier entry is slower, as surely as `duel`
    # finds a regression, and as surely again in fresh processes, is out of
    # order. Both versions are the same tree, and each worker learns which
    # entry it runs from its side (Duel.side). What `duel` does
    # besides (across the board, profiles, improvements) is about two
    # versions of the code, so a rank does none of it.
    # @api private
    class Ranking < Runner
      # What a pair's measurement says of it, by the verdict on its CPU
      # time (see Stats.decide): out of order where the earlier entry is
      # slower, and too close to call while that's unsettled. Otherwise,
      # it's in order.
      VERDICTS = {"slower" => "out of order", "unsettled" => "too close to call"}.freeze

      # A pair's verdict, from +result+, every measurement of it: "error",
      # "out of order" (confirmed), "too close to call", "in order", or "not
      # timed", where its CPU time was too little to judge.
      def self.verdict(result)
        return "error" if result.error
        return "out of order" if result.regressed.any?

        # (One that looked out of order, but wasn't in another measurement,
        # is in order: see .shown.)
        timed = shown(result).timed["cpu"] or return "not timed"
        (timed.fetch("verdict") == "unsettled") ? "too close to call" : "in order"
      end

      # The measurement of +result+ that its report shows: the first, but
      # where it looked out of order and another measurement cleared it,
      # that one (see .cleared?). That's its last: a pair is judged on CPU
      # time alone, so the first measurement not worse clears it, and it's
      # measured no more.
      def self.shown(result) = (result.confirmations.last if cleared?(result)) || result

      # Whether +result+ looked out of order, and another measurement of it
      # cleared it.
      def self.cleared?(result) = !result.error && result.regressed.empty? && result.worse.any?

      # Ranks the tree at Settings#candidate_dir, or the project's.
      def initialize(config, settings, out:)
        super(config, settings, settings.candidate_dir || config.root, out:)
      end

      # The tree it ranks.
      def root = File.expand_path(settings.candidate_dir || config.root)

      # Each pair's rank ({"name", "earlier", "later", "limit", "cpu",
      # "cases"}: see DSL#duel_rank), by the pair's name. Set by #run.
      # (Every benchmark it loads is a rank's pair: see #announce.)
      def ranks = @ranks ||= benchmarks.transform_values { |benchmark| Ranking.rank_of(benchmark) }

      # The rank +benchmark+ (as a worker describes it: see
      # Definition#to_h) is a pair of, from its meta (see DSL#duel_rank).
      def self.rank_of(benchmark)
        benchmark.fetch("meta").fetch("rank") #: Rank::rank
      end

      # The entries the ranks it ranked left out (their skip: said why: see
      # DSL#duel_rank), each {"rank", "entry", "reason"}: of every rank with
      # a pair it ranked, or whose name --filter matches. Set by #run.
      attr_reader :left_out

      # An iteration whose CPU time (the slower entry's) is more than this
      # many samples' is long: a sample of one takes that long, where one
      # of the length that the run's measuring aims for would do as well
      # (see #sample_ns), so the pair takes much longer than it must.
      LONG_ITERATION = 10

      # How a lane of `duel rank` judges a pair (see Duel::Judging): on its
      # CPU time alone (an entry's instructions, say, are no timing of the
      # other's), against its rank's limit where it gives one. A pair whose
      # baseline can't set it up is broken, not new: the baseline runs its
      # later entry, from the same tree.
      class Judging < Duel::Judging
        def metrics(benchmark, measured)
          cpu = measured.select { |spec| spec.fetch("name") == "cpu" }
          # (A worker of `duel rank` has ranks' pairs alone: see
          # Ranking#announce.)
          rank = Ranking.rank_of(benchmark)
          limit = rank.fetch("limit") or return cpu

          cpu.map { |spec| spec.dup.tap { |limited| limited["limit"] = limit } }
        end

        def new_on_baseline?(_benchmark) = false
      end

      # A ranking's judging (see Judging).
      JUDGING = Judging.new.freeze

      private

      # The kind of run it is (see Duel.mode), whose files its workers load
      # (c.files(:rank)).
      def mode = :rank

      # What #run does: measures every pair, and confirms what looked out
      # of order (see Runner#confirm).
      def compare_all
        # (A pair is judged on its CPU time alone: see Judging.)
        raise Error, "duel rank judges each pair on its CPU time, which c.measure(\"cpu\", skip: true) leaves out" if config.skip?("cpu")

        super
      end

      # Says what it ranks, the pairs +name+d, and what the ranks left
      # out. Fails where a benchmark is none of a rank's: one a plugin's
      # DSL method defined with duel(mode: :rank), which only duel_rank
      # defines.
      def announce(names)
        stray = benchmarks.find { |_, benchmark| !benchmark.fetch("meta").key?("rank") }&.first
        raise Error, "#{stray}: a benchmark of `duel rank`'s that's no rank's pair (duel(mode: :rank)): define ranks with duel_rank" if stray

        none = {} #: Hash[String, Duel::Rank::ranked]
        @left_out = left_out_of(records.fetch("ranks", none), names)
        out.puts "Ranking #{Runner.count(names.size, "pair")}, #{settings.jobs} at a time, in #{root} (out of order: a " \
          "#{(settings.confidence * 100).round(1)}% interval for the earlier entry's CPU time over the later's above " \
          "#{limits(names)}, #{interval_over})"
        @left_out.each { |left| out.puts "  #{left.fetch("rank")} leaves #{left.fetch("entry")} out: #{left.fetch("reason")}" }
      end

      # Nothing: what `duel` does besides (across the board, profiles,
      # improvements) is about two versions of the code.
      def conclude(_results, _names)
      end

      # The limit of a pair whose rank gives none: CPU time's (see
      # Config#measure), or the run's (--limit), as Lane judges it.
      def cpu_limit = config.measures.fetch("cpu", nil)&.fetch(:limit, nil) || settings.limit

      # The limits the pairs +name+d are judged against, as the run says
      # them: the one, where they share it, or each rank's.
      def limits(names)
        each = names.to_h do |name|
          rank = ranks.fetch(name)
          [rank.fetch("name"), rank.fetch("limit") || cpu_limit]
        end
        return format("%g", each.values.first || cpu_limit) if each.values.uniq.size <= 1

        "its rank's limit (#{each.map { |rank, limit| format("%s: %g", rank, limit) }.join(", ")})"
      end

      # What the ranks (+left+, by name: see DSL#duel_rank) left out, of those
      # with a pair +name+d, or whose own name --filter matches (with none
      # left, they have none: see #left_out).
      # (A pair's rank is its own: a rank's name may start another's, as
      # "parse" does "parse: json".)
      def left_out_of(left, names)
        ranked = names.map { |name| ranks.fetch(name).fetch("name") }
        left.flat_map do |rank, each|
          shown = "#{rank}: ".match?(settings.filter) || ranked.include?(rank)
          shown ? each.fetch("left_out").map { |entry, reason| {"rank" => rank, "entry" => entry, "reason" => reason} } : []
        end
      end

      def suspected(count) = "#{Runner.count(count, "pair")} that looked out of order"

      # (A pair is judged on CPU time alone, so what's slower never differs.)
      def more_times = "once more for each too close to call"

      def kind = "pair"

      def judging = JUDGING

      # The CPU time, in nanoseconds, that a sample of the pair of +result+
      # aims for, as its measuring says (see Duel::Measuring#sample_ns).
      def sample_ns(result) = measuring.sample_ns(benchmarks.fetch(result.name))

      # The pairs of +results+ whose iterations are long (see
      # LONG_ITERATION), each with its slower entry's CPU time an
      # iteration, in nanoseconds: for a pair with cases, its slowest
      # case's (see Worker.mean_of).
      def long(results)
        results.filter_map do |result|
          # (The measurement the report shows, as the verdict does: see .shown.)
          # (An error's isn't: what it says is what to do. It may keep the
          # timings of a measurement that looked out of order.)
          next if result.error

          shown = Ranking.shown(result)
          timed = shown.timed["cpu"] or next
          # (Timed, so measured, with an n.)
          n = shown.n #: Integer
          each = timed["longest"] || timed
          ns = [each.fetch("baseline"), each.fetch("candidate")].max.fdiv(n)
          [result, ns] if ns > sample_ns(result) * LONG_ITERATION
        end
      end

      # (With no pair, `duel rank` says there was nothing to rank: see
      # Command::Rank#nothing_to_rank.)
      def report(results, seconds)
        return if results.empty?

        out_of_order = results.reject { |r| r.regressed.empty? }
        errors = results.select(&:error)
        out.puts
        errors.each { |r| out.puts "ERROR #{r.name}: #{r.error}" }
        cut_short_note&.then { |note| out.puts "TIME LIMIT: #{note}" }
        out_of_order.each do |r|
          rank = ranks.fetch(r.name)
          out.puts "OUT OF ORDER #{r.name}: #{rank.fetch("later")} is faster than #{rank.fetch("earlier")}, #{every(r)}"
          explanation(r).each { |line| out.puts "  #{line}" }
        end
        long(results).each do |r, ns|
          out.puts format("LONG %s: %s, where %g ms would do: make an iteration smaller (fewer inputs, or smaller ones), and the pair settles " \
            "as surely, sooner", r.name, long_iteration(r, ns), sample_ns(r) / 1e6)
        end
        # (As the report says it: out of order, it was slower, so settled,
        # and cleared, it's as the measurement that cleared it says.)
        unsettled = results.count { |r| Ranking.verdict(r) == "too close to call" }
        out.puts format("%s in %.0fs: %d out of order, %s, %d too close to the limit to settle", Runner.count(results.size, "pair"), seconds,
          out_of_order.size, Runner.count(errors.size, "error"), unsettled)
      end

      # The measurements a pair out of order was slower in: every one, or,
      # where the run reached its time limit before it measured the pair
      # again as often as it usually does (see Runner#unconfirmed), every
      # one so far, and how many that was.
      def every(result)
        unconfirmed = cut_short&.fetch("unconfirmed") #: Array[String]?
        return "in every measurement" unless unconfirmed&.include?(result.name)

        "in every measurement so far (#{Runner.count(result.confirmations.size + 1, "measurement")}: the run reached its time limit)"
      end

      # A measurement of a pair, as Runner#line has a benchmark's, but its
      # CPU time's verdict as the pair's (see VERDICTS). (One that failed
      # has none.)
      def line(result)
        timed = result.timed["cpu"] or return super

        low, high = timed.fetch("interval")
        format("%s %-*s %5.1fs n=%-6d cpu %.3f [%.3f, %.3f] %s", result.worse.empty? ? " " : "!", width, result.name, result.seconds, result.n,
          timed.fetch("median"), low, high, VERDICTS.fetch(timed.fetch("verdict"), "in order"))
      end

      # How long +result+'s iteration takes, +ns+ of CPU time, and so its
      # sample. A pair with cases is long by its slowest case (see #long),
      # and its sample, sized by its quickest (see Lane#calibrate), can be
      # of more than one, and runs every case: it takes the slowest case's
      # n iterations at least. (Its n is that of the measurement +ns+ is
      # of: see #long.)
      def long_iteration(result, ns)
        return format("an iteration takes %.2fs of CPU time, so a sample (of one) does too", ns / 1e9) unless ranks.fetch(result.name).fetch("cases")

        # (Measured, so with an n.)
        n = Ranking.shown(result).n #: Integer
        format("an iteration of its slowest case takes %.2fs of CPU time, so a sample (of %d, of every case) takes %.2fs at least", ns / 1e9, n,
          ns * n / 1e9)
      end

      # What a pair out of order measured: each entry's CPU time, an
      # iteration (for a pair with cases, a case's geometric mean, which
      # its ratio is of: see Worker.mean_of), and how many times the later
      # entry's the earlier's is.
      def explanation(result)
        rank = ranks.fetch(result.name)
        # (Measured, so with an n, since it's out of order.)
        n = result.n #: Integer
        each = " (a case's geometric mean)" if rank.fetch("cases")
        result.regressed.map do |metric|
          timed = result.timed.fetch(metric)
          format("%s: %s %s, %s %s an iteration%s (%.2fx)", metric, rank.fetch("earlier"), amount(timed.fetch("candidate"), n, timed),
            rank.fetch("later"), amount(timed.fetch("baseline"), n, timed), each, timed.fetch("median"))
        end
      end
    end
  end
end
