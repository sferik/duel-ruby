# frozen_string_literal: true

require_relative "../cli"
require_relative "../ranking"
require_relative "../rank_report"

module Duel
  # The commands of `duel` registered with Duel.command, which `duel
  # NAME` requires from duel/command/NAME.
  module Command
    # `duel rank`: ranks the pairs of every rank (DSL#duel_rank) in one
    # tree (see Ranking), and fails where a pair is out of order. It runs
    # as `duel` does, so it's a CLI, with its own settings (#settle), run
    # (#perform) and reports (RankReport), and it sets no step outputs.
    # @api private
    class Rank < CLI
      Duel.command("rank", self)

      # Runs, and returns the exit status: 0 every pair in order (or
      # none to rank), 1 a pair out of order (or one failed), 2 couldn't
      # rank. (Its arguments are those after `rank`.)
      def run = execute

      private

      # The settings of `duel rank` (see CLI#parse), which ranks one tree,
      # whatever the run's event: no baseline, nor --force, which are
      # `duel`'s. Given as options, they're a mistake. Set by the
      # environment (DUEL_BASE, DUEL_FORCE), they're left out: a job that
      # runs `duel` too may set them (duel init's GitLab job sets
      # DUEL_FORCE for a run started by hand, say).
      def settle(settings)
        options = Settings.defaults.tap { |argv| parser(argv).parse(@argv) }
        given = [("--base" if options.base || options.base_dir), ("--force" if options.force)].compact
        raise OptionParser::InvalidOption, "#{given.join(", ")} (duel rank ranks one tree: --candidate's, or this one)" unless given.empty?

        settings.base = settings.base_dir = nil
        settings.force = false
        settings
      end

      # Builds the tree, and ranks it (see Ranking), and passes where every
      # pair is in order, or there's none to rank.
      def perform(config, settings)
        # (Built as `duel` builds the candidate: see Baseline#build.)
        Baseline.build(config, settings.candidate_dir || config.root, "the tree")
        ranking = Ranking.new(config, settings, out: @out)
        results = ranking.run
        return nothing_to_rank(ranking, settings) if results.empty?

        status = ranking.passed?(results) ? 0 : 1
        report = RankReport.new(ranking, results, settings: settings, exit: status)
        publish(-> { report.markdown }, -> { report.to_h })
        status
      end

      # Says there's nothing to rank, and why, and what +ranking+'s ranks
      # left out (a rank whose skip: left one entry has no pair), and
      # passes.
      def nothing_to_rank(ranking, settings)
        why = "no rank (duel_rank) has a pair to rank#{" that matches --filter" unless settings.filter.source.empty?}"
        @out.puts "duel: #{why}"
        left_out = ranking.left_out
        items = RankReport.left_out(left_out)
        publish(-> { Summary.note(Summary::NEUTRAL_MARK, "nothing to rank", why) + items.join + ("\n" unless items.empty?).to_s },
          -> { RankReport.note("nothing_to_compare", 0, "duel: #{why}", settings, left_out) })
        0
      end

      def verb = "rank"

      def note(status, exit, message, settings) = RankReport.note(status, exit, message, settings)

      # None: a rank comments on nothing, and would overwrite the outputs
      # of a `duel` run in the same job (see CLI#outputs).
      def outputs(_status)
      end
    end
  end
end
