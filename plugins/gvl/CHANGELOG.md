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

- `gvl_wait`'s settings say `size_samples: false`, as Duel 0.3.0 names
  `sizes_samples:`.
- `gvl_wait` measures the benchmarks judged on their timings alone,
  `judge: :timed`, which Duel's `only: :timing` became.
- It requires Duel 0.3.0 or later (`~> 0.3.0`), the release it's
  tested with, as Duel 0.3.0 changes what plugins and benchmarks call.

## [0.2.0] - 2026-11-16

No changes of its own: released in step with the other Duel gems.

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

The first release. duel-gvl is a Duel plugin, open source under the MIT
license. It needs Duel 0.1 and CRuby 3.4 or later, where it builds a
small C extension (elsewhere it installs without it, and measures
nothing).

### Added

- `c.use :gvl`: the `gvl_wait` metric, how long threads waited
  for the GVL in each sample of a benchmark with threads of its own, from
  Ruby's thread event hooks, in a C extension (CRuby), loaded in Duel's
  workers. It's judged on samples that wait a tenth of their CPU time or
  more on either version (`cpu_floor: 0.1`), against a limit of 1.5, and
  not across the board (`across: false`). It's in nanoseconds
  (`unit: "ns"`), so reports show it as time (`51.16µs → 817.9µs an
  iteration`).

[Unreleased]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.4.0...HEAD
[0.4.0]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.3.2...duel-gvl-v0.4.0
[0.3.2]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.3.1...duel-gvl-v0.3.2
[0.3.1]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.3.0...duel-gvl-v0.3.1
[0.3.0]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.2.0...duel-gvl-v0.3.0
[0.2.0]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.1.8...duel-gvl-v0.2.0
[0.1.8]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.1.7...duel-gvl-v0.1.8
[0.1.7]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.1.6...duel-gvl-v0.1.7
[0.1.6]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.1.5...duel-gvl-v0.1.6
[0.1.5]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.1.4...duel-gvl-v0.1.5
[0.1.4]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.1.3...duel-gvl-v0.1.4
[0.1.3]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.1.2...duel-gvl-v0.1.3
[0.1.2]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.1.1...duel-gvl-v0.1.2
[0.1.1]: https://github.com/sferik/duel-ruby/compare/duel-gvl-v0.1.0...duel-gvl-v0.1.1
[0.1.0]: https://github.com/sferik/duel-ruby/releases/tag/duel-gvl-v0.1.0
