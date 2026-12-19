# frozen_string_literal: true

module Duel
  # How a run judges a benchmark, once each version has measured it: on
  # which timed metrics, and whether one the baseline can't set up is new.
  # This, `duel`'s (DUEL), judges every timed metric measured on both
  # versions, and skips a benchmark the baseline can't set up, as new. A
  # kind of run that judges in its own way (see Config#mode) subclasses
  # it, and its runner gives its own (see Runner#judging), as duel-rank's
  # `duel rank` does.
  #
  #   class Check < Duel::Judging
  #     # On CPU time alone, against the limit that its definition gave.
  #     def metrics(benchmark, measured)
  #       limit = benchmark.fetch("meta").fetch("check").fetch("limit")
  #       measured.select { |spec| spec.fetch("name") == "cpu" }.map { |spec| spec.merge("limit" => limit) }
  #     end
  #   end
  class Judging
    # The timed metrics +benchmark+ (as a worker describes it, with its
    # "meta": see Definition#to_h) is judged on, of +measured+, the specs
    # of those measured on both versions (see Metric#to_h). Each is
    # judged against its "limit".
    def metrics(_benchmark, measured) = measured

    # Whether +benchmark+, which the candidate set up and the baseline
    # couldn't, is new: skipped, not broken.
    def new_on_baseline?(_benchmark) = true

    # Whether a benchmark that fails is tried on each version, to tell one
    # that only one of them can't run (Result#unable) from one that's
    # broken.
    def tries_each? = false

    # Whether what a benchmark is judged on besides its timings is
    # measured: its counts (allocations, say) and its peak memory.
    def counts? = true

    # `duel`'s judging.
    DUEL = new.freeze
  end
end
