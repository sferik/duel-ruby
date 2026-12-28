# frozen_string_literal: true

require_relative "test_helper"

# How `rake mutant:subjects` and `rake mutant:shard` read mutant's listing
# (tasks/mutant_shard.rb), in Duel and in each plugin, which has its own copy.
class MutantShardTest < DuelTest
  ROOT = File.expand_path("..", __dir__)
  COPIES = Dir[File.join(ROOT, "{.,plugins/*}/tasks/mutant_shard.rb")].freeze

  # Each copy under a module of its own, as they all define MutantShard.
  def shards
    COPIES.to_h { |path| [path, Module.new.tap { |namespace| namespace.module_eval(File.read(path), path) }::MutantShard] }
  end

  def assert_listed(subjects, listing)
    shards.each { |path, shard| assert_equal subjects, shard.listed(listing), path }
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
end
