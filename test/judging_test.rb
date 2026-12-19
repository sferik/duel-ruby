# frozen_string_literal: true

require_relative "test_helper"
require "duel/judging"

# How a run judges a benchmark (Duel::Judging): `duel`'s way, which a
# kind of run's judging builds on.
class JudgingTest < DuelTest
  cover "Duel::Judging*"

  # `duel` judges a benchmark on every timed metric measured on both
  # versions, and one the baseline can't set up is new.
  def test_duels
    judging = Duel::Judging::DUEL
    measured = [{"name" => "cpu"}, {"name" => "wall"}]

    assert_same measured, judging.metrics({"name" => "a", "meta" => {}}, measured)
    assert_same true, judging.new_on_baseline?({"name" => "a", "meta" => {}})
    assert_same false, judging.tries_each?
    assert_same true, judging.counts?
    assert_predicate judging, :frozen?
    assert_instance_of Duel::Judging, judging
  end
end
