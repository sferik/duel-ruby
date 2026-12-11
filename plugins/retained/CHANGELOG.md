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

- `retained_objects`' slack is `per_sample:` (16 objects a sample) and
  `per_iteration:` (one per two iterations), as Duel 0.3.0 names them,
  in place of `allowance:` and `tolerance:`:
  `c.measure("retained_objects", per_sample: 32)`.
- It requires Duel 0.3.0 or later (`~> 0.3.0`), the release it's
  tested with, as Duel 0.3.0 changes what plugins and benchmarks call.

## [0.2.0] - 2026-11-16

### Changed

- The kinds of object a regression shows are separated by `; `, as
  other plugins' statements are, rather than `, `: "an iteration: 3
  Array (lib/a.rb:1); 2 String (lib/b.rb:2)".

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

The first release. duel-retained is a Duel plugin, open source under
the MIT license. It needs Duel 0.1 and Ruby 3.4 or later, and measures
on CRuby alone (on JRuby and TruffleRuby it leaves itself out).

### Added

- `c.use :retained`: the `retained_objects` metric (CRuby), the
  objects each benchmark's iterations leave alive after a full garbage
  collection, with Duel's allowance of 16 a sample (for what's still on
  the machine stack when it stops) and tolerance of one per two
  iterations, both changed with `c.measure("retained_objects", ...)`.
  It measures straight through `untimed` blocks. Where a sample retained
  more than it's allowed (as `c.measure` leaves its allowance and
  tolerance), the regression shows what, an iteration: the
  objects' classes and where they were made, the three most (from
  allocation tracing during the sample).
- `retained_objects` is in objects (`unit: %w[object objects]`), so
  reports read "1 object → 2 objects an iteration" (the summary line,
  "retained_objects 3→5531", leaves out the unit its name ends in).
- Mutation tested: mutant kills every change to the plugin's code, in
  CI.
- RBS signatures in sig/, checked with Steep.

[Unreleased]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.4.0...HEAD
[0.4.0]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.3.2...duel-retained-v0.4.0
[0.3.2]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.3.1...duel-retained-v0.3.2
[0.3.1]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.3.0...duel-retained-v0.3.1
[0.3.0]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.2.0...duel-retained-v0.3.0
[0.2.0]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.1.8...duel-retained-v0.2.0
[0.1.8]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.1.7...duel-retained-v0.1.8
[0.1.7]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.1.6...duel-retained-v0.1.7
[0.1.6]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.1.5...duel-retained-v0.1.6
[0.1.5]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.1.4...duel-retained-v0.1.5
[0.1.4]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.1.3...duel-retained-v0.1.4
[0.1.3]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.1.2...duel-retained-v0.1.3
[0.1.2]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.1.1...duel-retained-v0.1.2
[0.1.1]: https://github.com/sferik/duel-ruby/compare/duel-retained-v0.1.0...duel-retained-v0.1.1
[0.1.0]: https://github.com/sferik/duel-ruby/releases/tag/duel-retained-v0.1.0
