# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/2.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.4.0] - 2026-12-12

The first release. duel-rank is a Duel plugin, open source under the
MIT license. It needs Ruby 3.3 or later, and the release of Duel that
adds `duel`'s `entry:`, `cases:` and `cpu:`.

### Added

- `c.use :rank`: `duel_rank` and `duel rank`, to check an order that
  your code claims, fastest first, such as a list of backends it
  prefers: `duel rank` measures each entry against every later one, in
  one tree, and fails if a later one is faster than an earlier one, by
  more than the limit (CPU time's, or the rank's own `limit:`), as
  surely as `duel` fails a regression, confirmed from scratch in fresh
  processes. A pair is judged on its CPU time alone, the benchmark
  thread's, or with `cpu: :process` the whole process's. Ranks go in
  files of their own (`duel/**/*_rank.rb`, or as `c.files(:rank)`
  says), which only `duel rank` loads, and it loads no others. `skip:`
  leaves out an entry that this Ruby can't run, and says why, once.
  `cases:` runs every case in each sample and judges an entry by the
  geometric mean of the cases' CPU times, so that each case counts the
  same, with each sample sized so that its quickest case alone takes
  long enough to measure, up to a second of every case's (less, with a
  short `--timeout`). `duel rank` says which pairs have an iteration so
  long that they take much longer than they need to. It writes its
  report with `--markdown` and `--json` (with `"kind": "rank"`), and to
  the job's summary on GitHub Actions, but sets no step outputs, so it
  comments on nothing and leaves a `duel` run's outputs in the same job
  alone.
- Mutation tested: mutant kills every change to the plugin's code, in
  CI.
- RBS signatures in sig/, checked with Steep.

[Unreleased]: https://github.com/sferik/duel-ruby/compare/duel-rank-v0.4.0...HEAD
[0.4.0]: https://github.com/sferik/duel-ruby/releases/tag/duel-rank-v0.4.0
