# frozen_string_literal: true

require "duel/cli"
require "duel/rank"
require "duel/rank/ranking"
require "duel/rank/report"

module Duel
  # The commands of `duel` registered with Duel.command, which `duel
  # NAME` requires from duel/command/NAME.
  module Command
    # `duel rank`: ranks the pairs of every rank (Duel::Rank::DSL#duel_rank)
    # in one tree (see Duel::Rank::Ranking), and fails where a pair is out
    # of order. It runs as `duel` does, so it's a CLI, with its own usage
    # (#usage), settings (#settle), run (#perform) and reports
    # (Duel::Rank::Report), and it sets no step outputs.
    # @api private
    class Rank < CLI
      Duel.command("rank", self)

      # What `duel rank --help` says first.
      USAGE = "Usage: duel rank [options]\n\n" \
        "Fails if a later entry of a rank (duel_rank) is faster than an earlier one, in this tree (--candidate's, or\n" \
        "this one). Its options are duel's, but --base and --force: it ranks one tree.\n\n"

      # Runs, and returns the exit status: 0 every pair in order (or
      # none to rank), 1 a pair out of order (or one failed), 2 couldn't
      # rank. (Its arguments are those after `rank`.)
      def run = execute

      private

      # The settings of `duel rank` (see CLI#parse), which ranks one tree,
      # whatever the run's event: no baseline, nor --force, which are
      # `duel`'s. Given as options, they're a mistake. Set by the
      # environment, they're left out (see #left_out_variables).
      def settle(settings)
        given = [("--base" if settings.base || settings.base_dir), ("--force" if settings.force)].compact
        raise OptionParser::InvalidOption, "#{given.join(", ")} (duel rank ranks one tree: --candidate's, or this one)" unless given.empty?

        settings
      end

      # DUEL_BASE and DUEL_FORCE, unchecked: a job that runs `duel` too
      # may set them (duel init's GitLab job sets DUEL_FORCE for a run
      # started by hand, say), and `duel rank` takes neither.
      def left_out_variables = %w[DUEL_BASE DUEL_FORCE]

      def usage = USAGE

      # Builds the tree, and ranks it (see Duel::Rank::Ranking), and passes
      # where every pair is in order, or there's none to rank. Fails where
      # .duel.rb doesn't use the plugin: its workers wouldn't have
      # duel_rank.
      def perform(config, settings)
        raise Error, ".duel.rb doesn't use duel-rank, whose ranks `duel rank` ranks: add c.use :rank" unless config.plugins.include?(:rank)

        # (Built as `duel` builds the candidate: see Baseline.build.)
        Baseline.build(config, settings.candidate_dir || config.root, "the tree")
        ranking = Duel::Rank::Ranking.new(config, settings, out:)
        results = ranking.run
        return nothing_to_rank(ranking, settings) if results.empty?

        status = ranking.passed?(results) ? 0 : 1
        report = Duel::Rank::Report.new(ranking, results, settings: settings, exit: status)
        publish(-> { report.markdown }, -> { report.to_h })
        status
      end

      # Says there's nothing to rank, and why, and what +ranking+'s ranks
      # left out (a rank whose skip: left one entry has no pair), and
      # passes.
      def nothing_to_rank(ranking, settings)
        why = "no rank (duel_rank) has a pair to rank#{" that matches --filter" unless settings.filter.source.empty?}"
        out.puts "duel: #{why}"
        left_out = ranking.left_out
        items = Duel::Rank::Report.left_out(left_out)
        publish(-> { Report.note(Report::NEUTRAL_MARK, "nothing to rank", why) + items.join + ("\n" unless items.empty?).to_s },
          -> { Duel::Rank::Report.note("nothing_to_compare", 0, "duel: #{why}", settings, left_out) })
        0
      end

      def verb = "rank"

      def note(status, exit, message, settings) = Duel::Rank::Report.note(status, exit, message, settings)

      # None: a rank comments on nothing, and would overwrite the outputs
      # of a `duel` run in the same job (see CLI#outputs).
      def outputs(_status)
      end
    end
  end
end
