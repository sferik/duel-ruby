# frozen_string_literal: true

require "json"
require "duel/report"
require_relative "ranking"

module Duel
  module Rank
    # A `duel rank` run's report (see Ranking): in Markdown (GitHub
    # Actions' job summary, or --markdown), the verdict and a table of every
    # pair, and as JSON (--json), the same, for a program to read. Its JSON
    # starts as every report does (see Duel::Report.head), with "kind": "rank",
    # and is documented in docs/json.md.
    # @api private
    class Report
      # What the JSON says of a pair's verdict (see Ranking.verdict).
      VERDICTS = {"error" => "error", "out of order" => "out_of_order", "too close to call" => "unsettled", "in order" => "in_order",
                  "not timed" => "not_timed"}.freeze

      # A run that didn't rank: +status+ ("nothing_to_compare", or
      # "error"), its +exit+ status, +message+, what it said, and what its
      # ranks left out (see Ranking#left_out: a rank whose skip: left too
      # few entries for a pair has none to rank).
      def self.note(status, exit, message, settings, left_out = [])
        none = [] #: Array[JSONReport::value]
        Duel::Report.head(status, exit, settings, message:, kind: "rank").merge("seconds" => nil, "root" => nil, "ruby" => nil,
          "pairs" => none, "left_out" => left_out, "cut_short" => nil)
      end

      # What +left_out+ (see Ranking#left_out) says in Markdown: an item of
      # a list for each, each starting a line.
      def self.left_out(left_out)
        left_out.map do |left|
          "\n- #{Duel::Report.code(left.fetch("rank"))} leaves #{Duel::Report.code(left.fetch("entry"))} out: #{Duel::Report.escape(left.fetch("reason"))}"
        end
      end

      # +ranking+ ran, and made +results+, as +settings+ say, and exits with
      # +exit+.
      def initialize(ranking, results, settings:, exit:)
        @ranking = ranking
        @results = results
        @settings = settings
        @exit = exit
        @ranks = ranking.ranks
        @verdicts = results.to_h { |result| [result, Ranking.verdict(result)] }
      end

      # Whether no pair is out of order (each is in order, too close to
      # call, or too quick to time), and none failed.
      def passed? = @results.all?(&:passed?)

      def markdown
        out_of_order = @verdicts.values.count("out of order")
        errors = @verdicts.values.count("error")
        failed = [("#{Runner.count(out_of_order, "pair")} out of order" if out_of_order.positive?),
          (Runner.count(errors, "error") if errors.positive?)].compact
        heading = failed.empty? ? "#{Duel::Report::PASSED_MARK} Duel: no pair out of order" : "#{Duel::Report::FAILED_MARK} Duel: #{failed.join(", ")}"
        cut_short = @ranking.cut_short_note&.then { |note| "\n\n**Time limit:** #{note}" }
        left_out = Report.left_out(@ranking.left_out)
        rows = @results.map { |result| row(result) }
        "### #{heading}\n\nRanked #{Duel::Report.code(@ranking.root)} on #{Duel::Report.code(ruby)}.#{cut_short}#{"\n" unless left_out.empty?}" \
          "#{left_out.join}\n\n" \
          "| Pair | Verdict | CPU time, earlier over later |\n|---|---|---|\n#{rows.join("\n")}\n"
      end

      def to_h
        Duel::Report.head(passed? ? "passed" : "failed", @exit, @settings, kind: "rank").merge(
          "seconds" => @ranking.seconds,
          "root" => @ranking.root,
          "ruby" => ruby,
          "pairs" => @results.map { |result| pair(result) },
          "left_out" => @ranking.left_out,
          "cut_short" => @ranking.cut_short
        )
      end

      private

      # The Ruby it ranked on (both sides run the same).
      def ruby = @ranking.rubies.fetch("candidate")

      # A pair's row: its rank's name and its entries, its verdict (one that
      # fails, in bold), and its CPU time's ratio, interval and limit (see
      # Ranking.shown), or its error's first line.
      def row(result)
        rank = @ranks.fetch(result.name)
        verdict = @verdicts.fetch(result)
        shown = %w[error out\ of\ order].include?(verdict) ? "**#{verdict}**" : verdict
        shown += " (measured again)" if Ranking.cleared?(result)
        timed = Ranking.shown(result).timed["cpu"]
        measured = if result.error then Duel::Report.escape(result.error.lines.first.chomp)
        elsif timed
          low, high = timed.fetch("interval")
          format("%.3f [%.3f, %.3f], limit %s", timed.fetch("median"), low, high, timed.fetch("limit"))
        end
        name, earlier, later = [rank.fetch("name"), rank.fetch("earlier"), rank.fetch("later")].map { |text| Duel::Report.code(Duel::Report.cell(text)) }
        "| #{name}: #{earlier} before #{later} | " \
          "#{shown} | #{measured} |"
      end

      def pair(result)
        rank = @ranks.fetch(result.name)
        shown = Ranking.shown(result)
        {"name" => result.name, "rank" => rank.fetch("name"), "earlier" => rank.fetch("earlier"), "later" => rank.fetch("later"),
         "clock" => rank.fetch("cpu"), "verdict" => VERDICTS.fetch(@verdicts.fetch(result)), "passed" => result.passed?,
         "iterations" => shown.n, "seconds" => shown.seconds, "confirmations" => result.confirmations.size, "cpu" => cpu(result), "error" => result.error}
      end

      # Its CPU time (see Ranking.shown): the earlier entry's over the
      # later's (the ratio's median, interval and limit), and each one's an
      # iteration (for a pair with cases, a case's geometric mean, which
      # the ratio is of: see Worker.mean_of), or nil where it wasn't judged
      # on it.
      def cpu(result)
        shown = Ranking.shown(result)
        timed = shown.timed["cpu"] or return

        # (Timed, so measured, with an n.)
        n = shown.n #: Integer
        {"ratio" => timed.fetch("median"), "interval" => timed.fetch("interval"), "limit" => timed.fetch("limit"), "pairs" => timed.fetch("pairs"),
         "processes" => timed["processes"], "verdict" => timed.fetch("verdict"), "earlier" => timed.fetch("candidate").fdiv(n),
         "later" => timed.fetch("baseline").fdiv(n), "unit" => timed.fetch("unit")}
      end
    end
  end
end
