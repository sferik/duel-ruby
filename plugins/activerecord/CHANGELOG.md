# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/2.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.4.0] - 2026-12-12

No changes of its own: released in step with the other Duel gems.

## [0.3.2] - 2026-12-02

### Added

- Ruby 3.3 support: it needed Ruby 3.4.

## [0.3.1] - 2026-11-22

No changes of its own: released in step with the other Duel gems.

## [0.3.0] - 2026-11-20

### Changed

- It requires Duel 0.3.0 or later (`~> 0.3.0`), the release it's
  tested with, as Duel 0.3.0 changes what plugins and benchmarks call.

## [0.2.0] - 2026-11-16

### Changed

- A regression's statements are shortened to 80 characters, ending in
  `…`, as duel-mysql's and duel-postgresql's are, rather than 100
  ending in `...`: where the plugins explain the same regression, their
  statements read alike.

## [0.1.8] - 2026-11-12

No changes of its own: released in step with the other Duel gems.

## [0.1.7] - 2026-11-10

No changes of its own: released in step with the other Duel gems.

## [0.1.6] - 2026-11-10

No changes of its own: released in step with the other Duel gems.

## [0.1.5] - 2026-11-08

No changes of its own: released in step with the other Duel gems.

## [0.1.4] - 2026-11-06

No changes of its own: released in step with the other Duel gems.

## [0.1.3] - 2026-11-04

No changes of its own: released in step with the other Duel gems.

## [0.1.2] - 2026-11-02

No changes of its own: released in step with the other Duel gems.

## [0.1.1] - 2026-10-26

No changes of its own: released in step with the other Duel gems.

## [0.1.0] - 2026-10-24

The first release. duel-activerecord is a Duel plugin, open source
under the MIT license. It needs Duel 0.1, Active Record 7.2 or later,
and Ruby 3.4 or later (or JRuby 10, or TruffleRuby 40).

### Added

- `c.use :activerecord`: the `active_record_queries`,
  `active_record_cached_queries`, `active_record_transactions` and
  `active_record_instantiations` metrics, from Active Record's
  notifications, and `active_record_query_time` when asked for
  (`query_time: true`), with `ignore:` to leave queries out. They're
  running totals (Duel's `c.metric`), subscribed to in workers only, as
  each worker opens the metric, and unsubscribed from as it closes it,
  when the worker ends. Where the queries regressed, Duel shows the
  statements each version sent most, and how many times an iteration
  (Duel's `details`). `active_record_query_time` is in nanoseconds
  (`unit: "ns"`), shown as time. The counts are in queries,
  transactions and records (`unit:`, each with its plural), so reports
  read "1 query → 2 queries".
- Mutation tested: mutant kills every change to the plugin's code, in
  CI.
- RBS signatures in sig/, checked with Steep.

[Unreleased]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.4.0...HEAD
[0.4.0]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.3.2...duel-activerecord-v0.4.0
[0.3.2]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.3.1...duel-activerecord-v0.3.2
[0.3.1]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.3.0...duel-activerecord-v0.3.1
[0.3.0]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.2.0...duel-activerecord-v0.3.0
[0.2.0]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.1.8...duel-activerecord-v0.2.0
[0.1.8]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.1.7...duel-activerecord-v0.1.8
[0.1.7]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.1.6...duel-activerecord-v0.1.7
[0.1.6]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.1.5...duel-activerecord-v0.1.6
[0.1.5]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.1.4...duel-activerecord-v0.1.5
[0.1.4]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.1.3...duel-activerecord-v0.1.4
[0.1.3]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.1.2...duel-activerecord-v0.1.3
[0.1.2]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.1.1...duel-activerecord-v0.1.2
[0.1.1]: https://github.com/sferik/duel-ruby/compare/duel-activerecord-v0.1.0...duel-activerecord-v0.1.1
[0.1.0]: https://github.com/sferik/duel-ruby/releases/tag/duel-activerecord-v0.1.0
