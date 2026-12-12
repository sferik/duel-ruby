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
  port was free when Duel chose it, but mysqld only binds it later, and
  on Windows any connection can be given that port in between. The
  server then failed with `Bind on TCP/IP port`. Now it's started again
  on another port (`w.on_free_port`), up to 3 times. This takes Duel
  0.3.2.
- Another's server that took a worker's port (another worker's, say) is
  no longer mistaken for the worker's own, as it answers just the same:
  the two versions could be measured on one server. Nor is that server shut down when
  the worker stops.

## [0.3.1] - 2026-11-22

No changes of its own: released in step with the other Duel gems.

## [0.3.0] - 2026-11-20

### Added

- libmysqlclient's `MYSQL_UNIX_PORT` (but on Windows) and, with `tcp`,
  `MYSQL_TCP_PORT` point at each worker's server, as duel-postgresql's
  `PGHOST` and `PGPORT` do, so a mysql2 client given no socket or port
  connects to it, not to the machine's MySQL.

### Changed

- `sql:` is what each worker's database runs once its server starts
  (a schema, say), in place of `setup:`, which is a hook's name
  everywhere else in Duel.
- `settings:` gives each worker's server more of its system variables,
  as a Hash (`settings: {sort_buffer_size: "4M"}`, passed as
  `--sort_buffer_size=4M`), as duel-postgresql's `settings:` does, in
  place of `args:`, a list of mysqld's options, as duel-redis's and
  duel-memcached's `settings:` do too. They come last, so they win over
  the plugin's own.
- `server:` is found by Duel's `Duel.find_program`, as duel-postgresql's
  is: a path is expanded (`~/mysql/bin/mysqld`, say), and a directory
  named `mysqld` on the `PATH` isn't taken for the program.
- It requires Duel 0.3.0 or later (`~> 0.3.0`), the release it's
  tested with, as Duel 0.3.0 changes what plugins and benchmarks call.

### Fixed

- With a `server:` path that isn't there, the error no longer says
  it's not on the PATH, and it asks for mysqld's path, as
  duel-postgresql's does for postgres's.

## [0.2.0] - 2026-11-16

### Added

- `tcp: true` starts each worker's server on a port of 127.0.0.1's
  alone, its URL `mysql2://root@127.0.0.1:PORT/duel`, with no
  `DUEL_MYSQL_SOCKET`. It's the default on Windows, whose MySQL has no
  Unix socket.

### Changed

- The plugin reads the server's statistics with a client of its own,
  in MySQL's protocol, so it no longer needs the trilogy gem (or a
  build of it for Windows). `Duel::MySQL.execute` and `.reset`
  return a `Duel::MySQL::Result`, and a statement that fails raises
  `Duel::MySQL::Error`. Reading a server's statistics allocates a few
  more objects than it did with Trilogy, which parsed MySQL's replies in
  C (58 a reading, against 53.5, in the plugin's own benchmark), and
  takes the same time. It gives up on a server that hasn't answered in
  10 seconds, raising `IOError`, where it would wait forever.

### Fixed

- A `server:` path with a backslash in it (Windows's,
  `C:\mysql\bin\mysqld`) is run as it is: the plugin looked for a
  program by that name on the `PATH`.
- On Windows, `mysqld.exe` on the `PATH` (or a `server:` path without
  its `.exe`) is found: the plugin looked for a file named `mysqld`.

## [0.1.8] - 2026-11-12

### Added

- Says each worker's server takes at most 450 MB
  (`Duel::MySQL.worker_memory`), so Duel 0.1.8 or later fits no more
  workers than that leaves room for, even where a server takes less as
  it starts.

## [0.1.7] - 2026-11-10

No changes of its own: released in step with the other Duel gems.

## [0.1.6] - 2026-11-10

No changes of its own: released in step with the other Duel gems.

## [0.1.5] - 2026-11-08

No changes of its own: released in step with the other Duel gems.

## [0.1.4] - 2026-11-06

### Fixed

- In trilogy's own repository, every worker would measure the bundle's
  release of trilogy, not its version's own, as the plugin required
  trilogy as it loaded, in `.duel.rb`, before the worker loaded the
  version. It now requires trilogy as it first connects: in the
  runner, to the server it started, and in a worker, once the version
  has loaded.

## [0.1.3] - 2026-11-04

No changes of its own: released in step with the other Duel gems.

## [0.1.2] - 2026-11-02

No changes of its own: released in step with the other Duel gems.

## [0.1.1] - 2026-10-26

No changes of its own: released in step with the other Duel gems.

## [0.1.0] - 2026-10-24

The first release. duel-mysql is a Duel plugin, open source under the
MIT license, and needs Duel 0.1, CRuby 3.4 or later (the trilogy gem is
a C extension, and TruffleRuby 40.0 fails inside it), and MySQL 8.0.30
or later (not MariaDB).

### Added

- `c.use :mysql`: a MySQL server for each Duel worker, on a Unix
  socket, its data directory copied from one made once (with Duel's
  `w.cached`, in the project's `tmp/duel/cache`), and the
  `mysql_queries`, `mysql_rows`, `mysql_rows_examined` and `mysql_time`
  metrics, from its status and `performance_schema`, as running totals
  (`c.metric`).
- `Duel::MySQL.url`, `Duel::MySQL.socket`, `Duel::MySQL.execute` and
  `Duel::MySQL.reset`, for benchmarks: `execute` and `reset` open a
  connection of their own, from the worker's `DUEL_MYSQL_SOCKET`.
  They're for `setup` hooks, and `once` and `untimed` blocks: while a
  benchmark is measured (`Duel.measuring?`) they raise `Duel::Error`, as what they run
  would be counted.
- A regression is explained by the statements (by digest) that did the
  most of it, on each version (Duel's `details`): how many times each
  ran an iteration, for `mysql_queries`, and their shares, for the rest.
- `mysql_time` is in µs (`unit: "µs"`), shown as time. `mysql_queries`,
  `mysql_rows` and `mysql_rows_examined` are in queries and rows
  (`unit:`, each with its plural), so reports read "1 query → 2
  queries".
- `mysql_time` is a `kind: :ratio` measure, left out of Duel's
  across-the-board check (`across: false`).
- `c.use :mysql` returns the plugin's own connection, opened in
  each worker (`c.in_worker`) and closed as it ends (`at_stop`). Its
  `value` fails outside a worker. The module keeps no connection.
- Built on Duel's plugin API: the server is spawned and set up with
  `Duel::Resource#spawn` and `#run`, its measures can be tuned or
  skipped like any (`c.measure("mysql_time", limit: 1.1)`), and its tests
  use `duel/testing`.
- Its metrics are costly to read (Duel's `costly`): a benchmark with an
  `around_iteration` hook reads the server's statistics only as each
  sample starts and stops, not twice an iteration, and what the hook
  sends the server (a transaction's `BEGIN` and `ROLLBACK`, say) is
  learned in each worker and subtracted.
- A reading reads only the statements that ran since the one before it
  (by their `LAST_SEEN`, from a second before it, so one counted while
  that one read is read again), and says which changed: explaining a
  stretch whose readings are one right after the other looks at those
  only, and one with a reading in between at every statement. Reading
  and explaining a sample cost what ran in it, not every statement the
  server has run so far. With 2000 statements and none run, the plugin's
  Ruby for a sample (two readings and its details) takes about 8µs and
  58 objects.
- A reading waits for clients only, not for the event scheduler or an
  event that's running: those whose thread shows a statement in
  `performance_schema.threads`, or counted in `Threads_running`, less
  the server's event threads.
- Mutation tested: mutant kills every change to the plugin's code, in
  CI.
- RBS signatures in sig/, checked with Steep.

[Unreleased]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.4.0...HEAD
[0.4.0]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.3.2...duel-mysql-v0.4.0
[0.3.2]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.3.1...duel-mysql-v0.3.2
[0.3.1]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.3.0...duel-mysql-v0.3.1
[0.3.0]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.2.0...duel-mysql-v0.3.0
[0.2.0]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.1.8...duel-mysql-v0.2.0
[0.1.8]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.1.7...duel-mysql-v0.1.8
[0.1.7]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.1.6...duel-mysql-v0.1.7
[0.1.6]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.1.5...duel-mysql-v0.1.6
[0.1.5]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.1.4...duel-mysql-v0.1.5
[0.1.4]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.1.3...duel-mysql-v0.1.4
[0.1.3]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.1.2...duel-mysql-v0.1.3
[0.1.2]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.1.1...duel-mysql-v0.1.2
[0.1.1]: https://github.com/sferik/duel-ruby/compare/duel-mysql-v0.1.0...duel-mysql-v0.1.1
[0.1.0]: https://github.com/sferik/duel-ruby/releases/tag/duel-mysql-v0.1.0
