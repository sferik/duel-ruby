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
  port was free when Duel chose it, but memcached only binds it later,
  and on Windows any connection can be given that port in between. The
  server then failed with `failed to listen on TCP port`. Now it's
  started again on another port (`w.on_free_port`), up to 3 times. This
  takes Duel 0.3.2.
- Another's server that took a worker's port (another worker's, say) is
  no longer mistaken for the worker's own, as it answers just the same:
  the two versions could be measured on one server.

## [0.3.1] - 2026-11-22

No changes of its own: released in step with the other Duel gems.

## [0.3.0] - 2026-11-20

### Changed

- `memcached_bytes`' slack is `per_iteration:`, as Duel 0.3.0 names it,
  in place of `tolerance:`: `c.measure("memcached_bytes",
  per_iteration: 8)`.
- `server:` is found by `Duel.find_program`, as every Duel plugin's
  is: a path (`~` expanded) as it is, or a name on the `PATH`. With
  none, the error says so (`no memcached on the PATH (give
  memcached's path as server:, or DUEL_MEMCACHED_SERVER)`), as
  duel-mysql's and duel-postgresql's do, where it was Ruby's
  `Errno::ENOENT`.
- `settings:` gives each worker's server more of its options, by their
  long names, as a Hash (`settings: {"memory-limit": 256}`, passed as
  `--memory-limit=256`, and a flag's value is `true`:
  `"disable-cas": true`), in place of `args:`, a list of them, as
  duel-postgresql's and duel-mysql's `settings:` do. They come last, so
  they win over the plugin's own.
- `Duel::Memcached.flush` is `Duel::Memcached.reset`, as MySQL's and
  PostgreSQL's plugins name what empties a worker's server.
- It requires Duel 0.3.0 or later (`~> 0.3.0`), the release it's
  tested with, as Duel 0.3.0 changes what plugins and benchmarks call.

## [0.2.0] - 2026-11-16

### Added

- `tcp: true` starts each worker's server on a port of 127.0.0.1's
  alone, its server `127.0.0.1:PORT`, rather than a Unix socket: the
  default on Windows, whose builds of memcached have no Unix socket.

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

The first release. duel-memcached is a Duel plugin, open source under
the MIT license. It needs Ruby 3.4 or later, Duel 0.1, and `memcached`
(1.6 or later) on the `PATH`.

### Added

- `c.use :memcached`: a memcached server for each Duel worker, on a
  Unix socket, and the `memcached_operations`, `memcached_misses` and
  `memcached_bytes` metrics (and `memcached_cpu`, with `cpu: true`), from
  its statistics, read over a connection of the plugin's own whose
  traffic isn't counted.
- `Duel::Memcached.servers` and `Duel::Memcached.flush`, for benchmarks:
  `flush` opens a connection of its own, from the worker's
  `DUEL_MEMCACHED_SERVERS`. It's for `setup` hooks, and `once` and
  `untimed` blocks: while a benchmark is measured (`Duel.measuring?`) it raises `Duel::Error`,
  as the flush would be counted.
- `c.use :memcached` returns the plugin's own connection, opened in each
  worker (`c.in_worker`) and closed as it ends (`at_stop`). Its
  `value` fails outside a worker, saying so. The module keeps no
  connection.
- `memcached_cpu` is a `kind: :ratio` measure, left out of Duel's
  across-the-board check (`across: false`), in microseconds
  (`unit: "µs"`), so reports show it as time. `memcached_bytes` is in
  bytes (`unit: "B"`), shown after the number. `memcached_operations`
  and `memcached_misses` are in operations and misses (`unit:`, each
  with its plural), so reports read "1 operation → 2 operations".
- Its metrics are costly to read (Duel's `costly`): a benchmark with an
  `around_iteration` hook reads the server's statistics only as each
  sample starts and stops, not twice an iteration, and what the hook
  sends the server (a transaction's `BEGIN` and `ROLLBACK`, say) is
  learned in each worker and subtracted.
- Reading the statistics allocates little: the reply is read whole into
  a buffer the connection reuses (`Connection#stats_reply`), and each
  metric's statistics are found and read in place, digit by digit. On
  memcached 1.6's 94 statistics, `memcached_cpu`'s reading allocates
  nothing, and the counted metrics' allocates only their Hash.
  `Duel::Memcached.sum` takes that reply.


[Unreleased]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.4.0...HEAD
[0.4.0]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.3.2...duel-memcached-v0.4.0
[0.3.2]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.3.1...duel-memcached-v0.3.2
[0.3.1]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.3.0...duel-memcached-v0.3.1
[0.3.0]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.2.0...duel-memcached-v0.3.0
[0.2.0]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.1.8...duel-memcached-v0.2.0
[0.1.8]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.1.7...duel-memcached-v0.1.8
[0.1.7]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.1.6...duel-memcached-v0.1.7
[0.1.6]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.1.5...duel-memcached-v0.1.6
[0.1.5]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.1.4...duel-memcached-v0.1.5
[0.1.4]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.1.3...duel-memcached-v0.1.4
[0.1.3]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.1.2...duel-memcached-v0.1.3
[0.1.2]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.1.1...duel-memcached-v0.1.2
[0.1.1]: https://github.com/sferik/duel-ruby/compare/duel-memcached-v0.1.0...duel-memcached-v0.1.1
[0.1.0]: https://github.com/sferik/duel-ruby/releases/tag/duel-memcached-v0.1.0
