# frozen_string_literal: true

module Duel
  # How a lane measures a benchmark, on both versions, before it's judged
  # (see Judging): how long a sample is, how many pairs of samples it
  # takes at most, and whether it stops once every timed metric is
  # decided. This, `duel`'s (DUEL), aims each sample at Lane::TARGET_NS
  # (ten times that for a benchmark judged on its timings alone, which
  # takes no counts), takes up to Lane::MAX_PAIRS pairs (Lane::
  # PROCESS_PAIRS, judged by process), and stops once it's sure. What
  # Duel works out from the samples (warming up, the floors, the
  # intervals and the verdicts) stays Duel's. A kind of run that
  # measures in its own way (see Config#mode) subclasses it, and its
  # runner gives its own (see Runner#measuring).
  #
  #   class Fixed < Duel::Measuring
  #     # Always 30 pairs of samples: a run as long whatever it finds.
  #     def most_pairs(_benchmark, by_process:) = 30
  #     def settle?(_benchmark) = false
  #   end
  class Measuring
    # The CPU time (or a plugin's timed metric's equivalent) that a sample
    # of +benchmark+ (as a worker describes it: see Definition#to_h) aims
    # for, in nanoseconds: long enough that a clock's resolution is lost
    # in it. Not a process benchmark's, each sample of which is a process.
    def sample_ns(benchmark) = benchmark.fetch("judge").include?("counted") ? Lane::TARGET_NS : Lane::TARGET_NS * 10

    # The most pairs of samples it takes of +benchmark+, judged over pairs
    # or, +by_process+, over workers (see Lane.by_process?: then they're
    # taken in rounds of a sample from every worker, MIN_ROUNDS at least).
    def most_pairs(_benchmark, by_process:) = by_process ? Lane::PROCESS_PAIRS : Lane::MAX_PAIRS

    # Whether it stops taking pairs of +benchmark+ once every timed metric
    # it's judged on is decided, or takes #most_pairs whatever they say.
    def settle?(_benchmark) = true

    # `duel`'s measuring.
    DUEL = new.freeze
  end
end
