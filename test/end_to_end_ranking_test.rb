# frozen_string_literal: true

require_relative "support/end_to_end"

# Ranking one tree (`duel rank`): entries that do the same work are in
# order either way, and one that does four times the work, ranked before
# the other, is out of order.
class EndToEndRankingTest < DuelTest
  include EndToEnd

  RANKS = <<~RUBY
    require "sample"

    duel_rank "same", order: %i[one other] do |_entry|
      Sample.work
    end

    duel_rank "wrong", order: [12_000, 3000] do |work|
      Sample.work_by(work)
    end
  RUBY

  def test_ranking
    dir = project(File.join(tmpdir, "tree"), extra: "def self.work_by(work) = work.times.sum { |i| i & 0xff }", benchmarks: RANKS)
    out = StringIO.new
    results = Duel::Ranking.new(Duel::Config.new(dir), settings, out:).run

    assert_equal ["same: one before other", "wrong: 12000 before 3000"], results.map(&:name)
    assert_predicate results.first, :passed?, out.string
    assert_equal "out of order", Duel::Ranking.verdict(results.last), out.string
    assert_includes out.string, "OUT OF ORDER wrong: 12000 before 3000: 3000 is faster than 12000, in every measurement"
  end

  # `duel` itself compares no rank's pairs.
  def test_duel_skips_them
    base = project(File.join(tmpdir, "base"), extra: "def self.work_by(work) = work", benchmarks: RANKS)
    candidate = project(File.join(tmpdir, "candidate"), extra: "def self.work_by(work) = work", benchmarks: RANKS)
    results, out = compare(base, candidate)

    assert_empty results, out
  end
end
