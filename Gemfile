# frozen_string_literal: true

source "https://rubygems.org"

gemspec

gem "rake"
gem "minitest"
gem "minitest-strict"
# The slow Rubies (JRuby, TruffleRuby) run the test files in several
# processes at once (see .github/workflows/test.yml).
gem "parallel_tests"
gem "standard", ">= 1.57"
gem "standard-performance"
gem "rubocop"
gem "rubocop-performance"
gem "rubocop-minitest"
gem "simplecov", ">= 1.3"

# Profiles of regressions (CRuby): optional for Duel's users.
gem "stackprof", platforms: :mri

platforms :mri do
  gem "mutant-minitest"
  # Type checking (sig/): Steep doesn't run on JRuby.
  # (4.3 or later: its core has Process::Tms#cutime and #cstime, which
  # ProcessSample reads.)
  gem "rbs", ">= 4.3"
  gem "steep"
end
