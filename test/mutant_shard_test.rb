# frozen_string_literal: true

require_relative "test_helper"

# What `rake mutant:subjects` and `rake mutant:shard` run
# (tasks/mutant_shard.rb), in Duel and in each plugin, which has its own copy.
class MutantShardTest < DuelTest
  ROOT = File.expand_path("..", __dir__)
  PATHS = Dir[File.join(ROOT, "{tasks,plugins/*/tasks}/mutant_shard.rb")].freeze

  # Stands in for Open3, and keeps the commands it's given.
  class Mutant
    Status = Struct.new(:success?)

    attr_reader :commands

    def answer(listing, success)
      @listing = listing
      @status = Status.new(success)
      @commands = []
    end

    def capture2(*command)
      @commands << command
      [@listing, @status]
    end
  end

  # Each copy, by its path, under a module of its own (they all define
  # MutantShard), with the mutant that it runs.
  COPIES = PATHS.to_h do |path|
    namespace = Module.new
    namespace.const_set(:Open3, Mutant.new)
    namespace.module_eval(File.read(path), path)
    [path, namespace]
  end.freeze

  def each_copy(listing = "", success: true)
    COPIES.each do |path, namespace|
      namespace::Open3.answer(listing, success)
      yield namespace::MutantShard, namespace::Open3, path
    end
  end

  def assert_listed(subjects, listing)
    each_copy(listing) { |shard, _mutant, path| assert_equal subjects, shard.subjects, path }
  end

  def test_every_plugin_has_a_copy
    assert_equal Dir[File.join(ROOT, "plugins/*/")].size + 1, COPIES.size
  end

  def test_a_listing_of_names
    assert_listed ["Duel.config", "Duel::Lane#runs?"], "Subjects in environment: 2\nDuel.config\nDuel::Lane#runs?\n"
  end

  def test_a_listing_with_the_number_of_mutations_before_each_name
    assert_listed ["Duel.config", "Duel::Lane#runs?"],
      "Subjects in environment: 2\nMutations in environment: 153\n  8 Duel.config\n145 Duel::Lane#runs?\n"
  end

  def test_a_listing_of_nothing
    assert_listed [], "Subjects in environment: 0\nMutations in environment: 0\n"
  end

  def test_every_subject_without_a_revision
    each_copy do |shard, mutant, path|
      shard.subjects
      shard.subjects("")

      assert_equal [%w[bundle exec mutant environment subject list]] * 2, mutant.commands, path
    end
  end

  def test_the_subjects_touched_since_a_revision
    each_copy do |shard, mutant, path|
      shard.subjects("main")

      assert_equal [%w[bundle exec mutant environment subject list --since main]], mutant.commands, path
    end
  end

  def test_a_listing_that_failed
    each_copy(success: false) do |shard, _mutant, path|
      assert_equal "mutant couldn't list its subjects", assert_raises(RuntimeError, path) { shard.subjects }.message
      assert_equal "mutant couldn't list its subjects touched since main", assert_raises(RuntimeError, path) { shard.subjects("main") }.message
    end
  end

  def test_the_shards_deal_the_subjects_out_in_turn
    each_copy do |shard, _mutant, path|
      assert_equal [%w[a d], %w[b e], %w[c]], (0...3).map { |index| shard.shard(%w[a b c d e], index, 3) }, path
    end
  end
end
