# frozen_string_literal: true

require_relative "lib/duel/rank/version"

Gem::Specification.new do |spec|
  spec.name = "duel-rank"
  spec.version = Duel::Rank::VERSION
  spec.authors = ["Erik Berlin"]
  spec.email = ["sferik@gmail.com"]
  spec.summary = "Rank alternatives in one version with Duel: duel rank fails where a later one is faster"
  spec.description = "A Duel plugin: duel_rank claims an order of alternatives (backends, say), fastest " \
    "first, and `duel rank` measures each against every one after it, in one tree, and fails where a " \
    "later one is faster than an earlier one, as surely as duel fails a regression."
  spec.homepage = "https://github.com/sferik/duel-ruby/tree/main/plugins/rank"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"

  spec.metadata = {
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "https://github.com/sferik/duel-ruby/blob/main/plugins/rank/CHANGELOG.md",
    "bug_tracker_uri" => "https://github.com/sferik/duel-ruby/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb", "sig/**/*.rbs", "LICENSE", "README.md", "CHANGELOG.md"]
  spec.require_paths = ["lib"]

  spec.add_dependency "duel", "~> 0.3.2"
end
