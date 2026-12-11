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

### Fixed

- A worker's server on a port (`tcp: true`, the default on Windows) no
  longer fails the run when another process takes its port first. The
  port was free when Duel chose it, but postgres only binds it later,
  and on Windows any connection can be given that port in between. The
  server then failed with `could not bind IPv4 address "127.0.0.1": Only
  one usage of each socket address`. Now it's started again on another
  port (`w.on_free_port`), up to 3 times. The same goes for the server
  that pg_ctl starts to build the cluster that each worker's copies.
  This takes Duel 0.3.2.
- Another's server that took a worker's port (another worker's, say) is
  no longer mistaken for the worker's own, as it answers just the same:
  the two versions could be measured on one server.

## [0.3.1] - 2026-11-22

### Fixed

- On macOS, a comparison no longer runs more workers' servers at once
  than there are System V shared memory segments for. Each postgres
  takes one, and macOS allows 32 in all, so Duel's 12 workers of each
  version, 24 servers, failed now and then with "could not create
  shared memory segment: No space left on device" before measuring
  anything (on a GitHub Actions macOS runner, say). The plugin tells
  Duel (as its `worker_limit`, with Duel 0.3.1 or later) to run no
  more of them at once than half of the segments not in use: 16 on a
  machine with none in use, so 1 benchmark at a time of 8 workers of
  each version. That's a margin, not a count: 24 servers fit, as a
  rule, but the servers that start and stop beside them took the rest
  once. Where a worker's server can't make its segment anyway, it fails
  saying to run fewer workers (`--processes`, `DUEL_PROCESSES` or
  `c.processes`, and `--jobs`), not only that postgres exited before it
  was ready.

## [0.3.0] - 2026-11-20

### Changed

- `postgresql_blocks`' settings say `size_samples: false`, as Duel 0.3.0
  names `sizes_samples:`.
- Its measures are named after the plugin, as every other Duel
  plugin's are (`mysql_*`, `redis_*`): `postgresql_queries`,
  `postgresql_rows`, `postgresql_blocks` and `postgresql_time`, in
  place of `postgres_queries`, `postgres_rows`, `postgres_blocks` and
  `postgres_time`. A `.duel.rb` that tunes one
  (`c.measure("postgres_time", limit: 1.1)`) needs the new name.
- `sql:` is what each worker's database runs once its server starts
  (a schema, say), in place of `setup:`, which is a hook's name
  everywhere else in Duel.
- `server:` names the server to run, its `postgres` (a path, or a name
  on the `PATH`), as the other server plugins' `server:` does, in place
  of `bin:`, its directory, and `DUEL_POSTGRESQL_SERVER` in place of
  `DUEL_POSTGRESQL_BIN`. Its other programs (`initdb`, `pg_ctl`) are
  next to it.
- `tcp: true` starts each worker's server on a port of 127.0.0.1's
  alone, with no Unix socket, as the other server plugins' does, and is
  the default on Windows. It was a side effect of `pg_ctl: true`, which
  only says what starts the server now.
- `server:` is found by Duel's `Duel.find_program`, as duel-mysql's
  is: one with a `\` in it is a path off Windows too, and a name on the
  `PATH` is taken as it is as well as with `.exe`.
- It requires Duel 0.3.0 or later (`~> 0.3.0`), the release it's
  tested with, as Duel 0.3.0 changes what plugins and benchmarks call.

## [0.2.0] - 2026-11-16

### Added

- `pg_ctl: true` starts each worker's server with `pg_ctl`, on a port of
  127.0.0.1's alone, rather than with `postgres` on a Unix socket, and
  stops it with `pg_ctl stop`. It's the default on Windows, where
  `postgres` won't run with an administrator's rights (CI's runners
  have them), which `pg_ctl` drops: the cluster's made there in a
  directory `initdb` makes itself, and its database on a server `pg_ctl`
  starts, as single-user mode is `postgres`'s alone.

### Fixed

- On Windows, `postgres.exe` on the `PATH` is found: the plugin
  looked for a file named `postgres`.

## [0.1.8] - 2026-11-12

No changes of its own: released in step with the other Duel gems.

## [0.1.7] - 2026-11-10

No changes of its own: released in step with the other Duel gems.

## [0.1.6] - 2026-11-10

No changes of its own: released in step with the other Duel gems.

## [0.1.5] - 2026-11-08

No changes of its own: released in step with the other Duel gems.

## [0.1.4] - 2026-11-06

### Fixed

- In pg's own repository, every worker measured the bundle's release
  of pg, not its version's own, as the plugin required pg as it
  loaded, in `.duel.rb`, before the worker loaded the version. It now
  requires pg once it's used: in the runner, to start the server, and
  in a worker, once the version has loaded.

## [0.1.3] - 2026-11-04

No changes of its own: released in step with the other Duel gems.

## [0.1.2] - 2026-11-02

No changes of its own: released in step with the other Duel gems.

## [0.1.1] - 2026-10-26

No changes of its own: released in step with the other Duel gems.

## [0.1.0] - 2026-10-24

The first release. duel-postgresql is a Duel plugin, open source under
the MIT license, and needs Duel 0.1, Ruby 3.4 or later (CRuby, or
TruffleRuby 40: the pg gem is a C extension), and PostgreSQL 14 or
later, with `pg_stat_statements`.

### Added

- `c.use :postgresql`: a PostgreSQL server for each Duel worker,
  on a Unix socket, its cluster copied from one made once (with Duel's
  `w.cached`, in the project's `tmp/duel/cache`), and
  the `postgres_queries`, `postgres_rows`, `postgres_blocks` and
  `postgres_time` metrics, from `pg_stat_statements`, as running totals
  (`c.metric`).
- `Duel::PostgreSQL.url`, `Duel::PostgreSQL.execute` and
  `Duel::PostgreSQL.reset`, for benchmarks: `execute` and `reset` open a
  connection of their own, from the worker's `DUEL_POSTGRESQL_URL`.
  They're for `setup` hooks, and `once` and `untimed` blocks: while a
  benchmark is measured (`Duel.measuring?`) they raise `Duel::Error`, as what they run
  would be counted.
- Each worker's server's URL is in `DUEL_POSTGRESQL_URL`, and in
  `DATABASE_URL` too, by default (`env:`). It names its user in its
  query, `postgres:///duel?host=...&port=5432&user=postgres`, so that
  Rails, which parses `DATABASE_URL` with Ruby's URI, boots with it
  (duel-rails with `database: :postgresql`).
- A regression is explained by the statements that did the most of it,
  on each version (Duel's `details`): how many times each ran an
  iteration, for `postgres_queries`, and their shares, for the rest.
- `postgres_time` is in µs (`unit: "µs"`), shown as time.
  `postgres_queries`, `postgres_rows` and `postgres_blocks` are in
  queries, rows and blocks (`unit:`, each with its plural), so reports
  read "1 query → 2 queries".
- `postgres_blocks` and `postgres_time` are `kind: :ratio` measures, and
  `postgres_time` is left out of Duel's across-the-board check
  (`across: false`).
- A query sent with the extended protocol (as Active Record sends
  every one) inside a transaction is counted as it runs, not as the
  connection's next statement does: before each reading, every
  connection of the worker's left idle in a transaction has its unnamed
  portal closed. So an iteration's last query, inside an
  `around_iteration` hook's transaction (duel-rails's
  `Duel::Rails::ROLLBACK`), is the iteration's, and the hook's `BEGIN`
  and `ROLLBACK` aren't.
- `c.use :postgresql` returns the plugin's own connection, opened
  in each worker (`c.in_worker`) and closed as it ends (`at_stop`). Its
  `value` fails outside a worker. The module keeps no connection.
- Built on Duel's plugin API: the server is spawned and set up with
  `Duel::Resource#spawn` and `#run`, its measures can be tuned or
  skipped like any (`c.measure("postgres_time", limit: 1.1)`), and its tests
  use `duel/testing`.
- Its metrics are costly to read (Duel's `costly`): a benchmark with an
  `around_iteration` hook reads the server's statistics only as each
  sample starts and stops, not twice an iteration, and what the hook
  sends the server (a transaction's `BEGIN` and `ROLLBACK`, say) is
  learned in each worker and subtracted.
- A reading of `pg_stat_statements` makes numbers only for the
  statements that changed since the last reading, and shares the rest
  with it, and a sample's statements are told from those that changed
  alone. pg decodes the counts and times (a type map), so no String is
  made for a number. Reading 2,000 statements, 10 of them changed,
  allocates 26 objects.
- Mutation tested: mutant kills every change to the plugin's code, in
  CI.
- RBS signatures in sig/, checked with Steep.

[Unreleased]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.4.0...HEAD
[0.4.0]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.3.2...duel-postgresql-v0.4.0
[0.3.2]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.3.1...duel-postgresql-v0.3.2
[0.3.1]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.3.0...duel-postgresql-v0.3.1
[0.3.0]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.2.0...duel-postgresql-v0.3.0
[0.2.0]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.1.8...duel-postgresql-v0.2.0
[0.1.8]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.1.7...duel-postgresql-v0.1.8
[0.1.7]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.1.6...duel-postgresql-v0.1.7
[0.1.6]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.1.5...duel-postgresql-v0.1.6
[0.1.5]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.1.4...duel-postgresql-v0.1.5
[0.1.4]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.1.3...duel-postgresql-v0.1.4
[0.1.3]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.1.2...duel-postgresql-v0.1.3
[0.1.2]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.1.1...duel-postgresql-v0.1.2
[0.1.1]: https://github.com/sferik/duel-ruby/compare/duel-postgresql-v0.1.0...duel-postgresql-v0.1.1
[0.1.0]: https://github.com/sferik/duel-ruby/releases/tag/duel-postgresql-v0.1.0
