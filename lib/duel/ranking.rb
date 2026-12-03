# frozen_string_literal: true

require_relative "runner"

module Duel
  # `duel rank`: measures each pair of every rank (see DSL#duel_rank) in
  # one tree, as `duel` measures a benchmark on two versions, with the
  # pair's later entry as the baseline and its earlier entry as the
  # candidate. A pair whose earlier entry is slower, as surely as `duel`
  # finds a regression, and as surely again in fresh processes, is out of
  # order. Both versions are the same tree, and each worker learns which
  # entry it runs from its environment (RANK_SIDE). What `duel` does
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
      # is in order.)
      timed = result.timed["cpu"] or return "not timed"
      (timed.fetch("verdict") == "unsettled") ? "too close to call" : "in order"
    end

    # Ranks the tree at Settings#candidate_dir, or the project's.
    def initialize(config, settings, out:)
      super(config, settings, settings.candidate_dir || config.root, out:)
    end

    # The tree it ranks.
    def root = File.expand_path(@base_root)

    # Each pair's rank ({"name", "earlier", "later", "limit"}: see
    # DSL#duel_rank), by the pair's name. Set by #run.
    def ranks = @benchmarks.filter_map { |name, benchmark| benchmark.fetch("rank")&.then { |rank| [name, rank] } }.to_h

    private

    # Each version, prepared as Runner#prepare does, and told its side
    # (see RANK_SIDE).
    def prepare = super.each_value { |side| side.env = side.env.merge(RANK_SIDE => side.label) }

    # What #run does: measures every pair, and confirms what looked out of
    # order (see Runner#confirm).
    def compare_all
      @sides = prepare
      fit
      @across = {}
      results = with_lanes do |lanes|
        benchmarks = @benchmarks = lanes.first.benchmarks
        names = benchmarks.select { |_, benchmark| benchmark.fetch("rank") }.keys.grep(@settings.filter)
        @out.puts "Ranking #{Runner.count(names.size, "pair")}, #{@settings.jobs} at a time, in #{root} (out of order: a " \
          "#{(@settings.confidence * 100).round(1)}% interval for the earlier entry's CPU time over the later's above " \
          "#{cpu_limit}, or its rank's limit, #{interval_over})"
        @rubies = lanes.first.rubies
        measure_all(lanes, names)
      end
      confirm(results.select { |r| r.worse.any? })
      report(results, @seconds = monotonic - @started)
      results
    end

    # The limit of a pair whose rank gives none: CPU time's (see
    # Config#measure), or the run's (--limit), as Lane judges it.
    def cpu_limit = @config.measures.fetch("cpu", nil)&.fetch(:limit, nil) || @settings.limit

    def suspected(count) = "#{Runner.count(count, "pair")} that looked out of order"

    def report(results, seconds)
      out_of_order = results.reject { |r| r.regressed.empty? }
      errors = results.select(&:error)
      @out.puts
      errors.each { |r| @out.puts "ERROR #{r.name}: #{r.error}" }
      cut_short_note&.then { |note| @out.puts "TIME LIMIT: #{note}" }
      out_of_order.each do |r|
        rank = ranks.fetch(r.name)
        @out.puts "OUT OF ORDER #{r.name}: #{rank.fetch("later")} is faster than #{rank.fetch("earlier")}, in every measurement"
        explanation(r).each { |line| @out.puts "  #{line}" }
      end
      # (Out of order, it was slower: settled.)
      unsettled = results.count(&:unsettled?)
      @out.puts format("%s in %.0fs: %d out of order, %s, %d too close to the limit to settle", Runner.count(results.size, "pair"), seconds,
        out_of_order.size, Runner.count(errors.size, "error"), unsettled)
    end

    # A measurement of a pair, as Runner#line has a benchmark's, but its
    # CPU time's verdict as the pair's (see VERDICTS). (One that failed
    # has none.)
    def line(result)
      timed = result.timed["cpu"] or return super

      low, high = timed.fetch("interval")
      format("%s %-48s %5.1fs n=%-6d cpu %.3f [%.3f, %.3f] %s", result.worse.empty? ? " " : "!", result.name, result.seconds, result.n,
        timed.fetch("median"), low, high, VERDICTS.fetch(timed.fetch("verdict"), "in order"))
    end

    # What a pair out of order measured: each entry's CPU time, an
    # iteration, and how many times the later entry's the earlier's is.
    def explanation(result)
      rank = ranks.fetch(result.name)
      # (Measured, so with an n, since it's out of order.)
      n = result.n #: Integer
      result.regressed.map do |metric|
        timed = result.timed.fetch(metric)
        format("%s: %s %s, %s %s an iteration (%.2fx)", metric, rank.fetch("earlier"), amount(timed.fetch("candidate"), n, timed),
          rank.fetch("later"), amount(timed.fetch("baseline"), n, timed), timed.fetch("median"))
      end
    end
  end
end
