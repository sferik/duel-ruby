# frozen_string_literal: true

require_relative "support/end_to_end"
require "duel/ranking"

# Ranking one tree (`duel rank`): entries that do the same work are in
# order either way, one that does four times the work, ranked before the
# other, is out of order, and one with cases is judged on them all.
class EndToEndRankingTest < DuelTest
  include EndToEnd

  RANKS = <<~RUBY
    require "sample"

    duel_rank "same", order: %i[one gone other], skip: ->(entry) { "no \#{entry} here" if entry == :gone } do |_entry|
      Sample.work
    end

    duel_rank "wrong", order: [12_000, 3000] do |work|
      Sample.work_by(work)
    end

    duel_rank "cases", order: [1, 4], cases: {small: 1000, big: 4000} do |times, work|
      Sample.work_by(work * times)
    end
  RUBY

  # A project whose ranks are in a file of their own, and whose
  # benchmarks' file only `duel` can load.
  def ranked_project(dir)
    project(dir, extra: "def self.work_by(work) = work.times.sum { |i| i & 0xff }",
      benchmarks: %(raise "a benchmark's file, loaded by `duel rank`" if Duel.mode == :rank\n#{DEFAULT_BENCHMARKS}))
    File.write(File.join(dir, "duel", "sample_rank.rb"), RANKS)
    dir
  end

  def test_ranking
    dir = ranked_project(File.join(tmpdir, "tree"))
    out = StringIO.new
    ranking = Duel::Ranking.new(Duel::Config.new(dir), settings, out:)
    results = ranking.run

    assert_equal ["same: one before other", "wrong: 12000 before 3000", "cases: 1 before 4"], results.map(&:name)
    assert_predicate results.first, :passed?, out.string
    assert_equal "out of order", Duel::Ranking.verdict(results[1]), out.string
    assert_includes out.string, "OUT OF ORDER wrong: 12000 before 3000: 3000 is faster than 12000, in every measurement"
    assert_equal "in order", Duel::Ranking.verdict(results[2]), out.string
    assert_equal [{"rank" => "same", "entry" => "gone", "reason" => "no gone here"}], ranking.left_out
    assert_includes out.string, "\n  same leaves gone out: no gone here\n"
  end

  # `duel` never loads the ranks' files.
  def test_duel_doesnt_load_them
    base = ranked_project(File.join(tmpdir, "base"))
    candidate = ranked_project(File.join(tmpdir, "candidate"))
    File.write(File.join(candidate, "duel", "sample_rank.rb"), %(raise "a rank's file, loaded by `duel`"))
    results, out = compare(base, candidate)

    assert_equal ["work"], results.map(&:name), out
  end
end
