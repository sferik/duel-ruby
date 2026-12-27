# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/2.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- The label that accepts a regression runs the Duel job again, as in
  Duel's own workflows: `bin/rails generate duel:install` writes a third
  workflow, `.github/workflows/perf-label.yml`, for it, as GitHub blocks
  `pull_request_target` by default in public repositories. Run it with
  `--check` to see what to change in
  `.github/workflows/perf-comment.yml`.
- The workflows that `bin/rails generate duel:install` writes can set up
  Ruby 4.1.0: they name v1.353.0 of `ruby/setup-ruby`, not a release from
  before it (https://github.com/sferik/duel-ruby/issues/84). Run it with
  `--check` to see what to change in yours.

## [0.5.0] - 2026-12-22

### Changed

- The badge that the Perf workflow keeps says "regression accepted", in
  amber, where the pull request's label accepted a push's regression, as
  `duel init --badge`'s does. It needs Duel 0.5.0, whose `duel badge`
  takes `--regression`.
- In the Perf workflow that `bin/rails generate duel:install` writes,
  the Mark the commit passed job waits only for another that moves the
  same branch, as `duel init`'s does, so one runtime's doesn't cancel
  another's.

### Fixed

- The Perf workflow that `bin/rails generate duel:install` writes says
  to accept a regression with `git push --force`. It left out
  `--force`, which the branch that Duel marks passed needs, so the push
  was rejected.

## [0.4.0] - 2026-12-14

### Changed

- The Perf workflow that `bin/rails generate duel:install` writes
  passes the Duel job's new `faster` output on to `duel comment`, so
  that `c.comment = :changes` and `c.comment = :improvements` comment
  on a pull request that made a benchmark faster, as Duel's own
  workflows do. The `.duel.rb` it writes lists both among
  `c.comment`'s choices.

## [0.3.2] - 2026-12-02

### Added

- Ruby 3.3 support: it needed Ruby 3.4.

## [0.3.1] - 2026-11-22

### Changed

- The Perf comment workflow that `bin/rails generate duel:install`
  writes has a concurrency group, as `duel init`'s does: each Perf
  run's report has a run of its own, which nothing cancels, and a pull
  request's label changes run in turn.

### Fixed

- The Perf workflow that `bin/rails generate duel:install` writes
  guards the app's default branch, as `duel init`'s does: the branch
  origin's HEAD names, or else `main`, or `master`, whichever is there.
  It guarded `main` whatever the repository's was. The comments of the
  `.duel.rb` it writes on `c.fail_on` and `c.push_base` name it too.

## [0.3.0] - 2026-11-20

### Changed

- The Perf workflows that `bin/rails generate duel:install` writes
  install exactly the release of Duel they were written with, in their
  jobs that write or comment, and name each action they use by its
  commit, as Duel's own do.
- The badge's Markdown, in a comment of the Perf workflow that
  `bin/rails generate duel:install` writes, links to that workflow's
  runs (`perf.yml`, or for an app in a subdirectory,
  `perf-<its path>.yml`), as Duel's own does.
- The `.duel.rb` that `bin/rails generate duel:install` writes shows
  `c.accept_label = "duel: accept"` commented out, now that it's Duel's
  default.
- The Perf workflow that `bin/rails generate duel:install` writes gives
  Duel no `DUEL_BASE`, as Duel finds the baseline from the run's event
  now, and finds the baseline's Ruby from `bundle exec duel base`, once
  the app's Ruby is set up.
- The Perf workflow that `bin/rails generate duel:install` writes has
  the jobs for pushes whatever `.duel.rb` says, as they run where Duel
  says to, and finds no accepted change on a schedule itself: Duel
  does, from `.duel.rb`.
- `duel_request` takes `judge:`, as `duel` does now, in place of `only:`
  and `peak_memory:`.
- The database server's plugin's options are `database_options:`, a
  Hash (`database_options: {sql: File.read("db/structure.sql")}`), not
  every option `c.use :rails` doesn't take, so a misspelled one fails
  rather than going to the plugin, or with `:sqlite`, nowhere. And
  `query_time:` is duel-activerecord's alone: to time queries,
  `c.use :activerecord, query_time: true` before `c.use :rails`.
- The Perf workflow that `bin/rails generate duel:install` writes
  comments on a pushed commit, marks a push passed, and updates the
  badge with Duel 0.3.0's `duel comment --commit`, `duel mark-passed`
  and `duel badge`, from RubyGems, as Duel's own does, in place of the
  shell they ran.
- It requires Duel 0.3.0 and duel-activerecord 0.3.0 or later
  (`~> 0.3.0`), the releases it's tested with, as Duel 0.3.0 changes
  what plugins and benchmarks call.

## [0.2.0] - 2026-11-16

### Changed

- The Perf comment workflow that `bin/rails generate duel:install`
  writes installs Duel 0.2 (`~> 0.2.0`), as Duel's own does.

## [0.1.8] - 2026-11-12

### Added

- `bin/rails generate duel:install --check` says how the app's
  workflows differ from what the generator writes, as a diff, writes
  nothing, and exits with 1 where one does.

### Changed

- The generator's comment workflow is Duel's: it posts a report from a
  fork's pull request as Markdown, like any other, instead of as text in
  a code block, and runs `duel comment`, from RubyGems, which also hides
  Duel's earlier comments as outdated.

## [0.1.7] - 2026-11-10

No changes of its own: released in step with the other Duel gems.

## [0.1.6] - 2026-11-10

### Added

- The generator's workflows do what `duel init`'s do with the label that
  accepts a regression: the comment workflow runs the Duel job again
  when the label is added or taken off, and on a schedule, the Duel job
  compares with the last change merged with the label since the last
  release.

### Fixed

- The comment workflow fences a fork's report that has a NUL byte as it
  does any other (see Duel's changelog).
- The Mark the commit passed job runs one at a time for each branch, so
  two pushes that pass before the branch exists can't both try to make
  it (see Duel's changelog).

## [0.1.5] - 2026-11-08

### Changed

- `rails generate duel:install` writes the Comment on the commit and
  Mark the commit passed jobs only where `.duel.rb` asks for them, as
  `duel init` does.
- `rails generate duel:install` writes the Update the badge job only
  with `--badge`, as `duel init` does, so the workflow it writes by
  default only reads.
- The `.duel.rb` that `rails generate duel:install` writes sets
  `c.accept_label = "duel: accept"`, as `duel init`'s does.

### Fixed

- The Perf comment workflow that `rails generate duel:install` writes
  shows a fork's report as text, in a code block, as the workflow that
  `duel init` writes does.
- The Update the badge job, in the workflow that
  `rails generate duel:install` writes, now writes the badge's image
  itself instead of downloading it from Duel's repository.
- Two pushes' runs of the Update the badge job, in the workflow that
  `rails generate duel:install` writes, could overlap, and an older
  push's could write its badge over a newer one's. The job now runs
  one at a time, as in the workflow that `duel init` writes.

## [0.1.4] - 2026-11-06

### Fixed

- Where a repository's history was replaced, so the commit that
  `duel/passed/BRANCH` marks has no history in common with a push, the
  Mark the commit passed job in the workflow that
  `rails generate duel:install` writes failed, as GitHub can't compare
  the two. It now moves the branch to the push, as it does where
  history was rewritten. Update the job in
  `.github/workflows/perf.yml` to pick this up.

## [0.1.3] - 2026-11-04

### Added

- The workflow that `rails generate duel:install` writes keeps Duel's
  badge, which turns red when Duel fails a push to the default branch,
  as the workflow that `duel init` writes does.

### Fixed

- The workflow that `rails generate duel:install` writes no longer
  moves the branch that marks the last commit Duel passed backward,
  when two pushes run at once and the older one finishes last.
- Where a branch named `duel` keeps that workflow from making its
  branches, as Git can't have both, the job's error names it.

## [0.1.2] - 2026-11-02

### Added

- The `.duel.rb` that `rails generate duel:install` writes shows Duel's
  new settings: `c.fail_on`, to fail a regression only in a pull
  request, `c.accept_label`, a pull request label that accepts a
  regression, and `c.push_base`, to compare a push with the last commit
  that Duel passed.
- The workflow that `rails generate duel:install` writes passes a pull
  request's labels to Duel, for `c.accept_label`, comments on a pushed
  commit when only a pull request fails (`c.fail_on`), and with
  `c.push_base = :last_passed`, marks a push passed with a branch of its
  own (`duel/passed/main` for `main`).
- The workflow runs for a merge queue (`merge_group`), and compares its
  group with the queue's base, so the Duel check can be required with a
  merge queue.

### Changed

- To upgrade an app that ran `rails generate duel:install` before 0.1.2,
  run it again, and let it overwrite `.github/workflows/perf.yml` (or
  `perf-<its path>.yml`, for an app in a subdirectory), then carry over
  any edits of your own. Keep your `.duel.rb`. Kept, the old workflow
  comments on a pull request itself, and with the new one, every
  comment comes twice.
- A pull request gets its comment from a second workflow that the
  generator writes, `.github/workflows/perf-comment.yml` (or
  `perf-<its path>-comment.yml`), which runs once the Perf workflow has
  (`workflow_run`), with a token that can write, so a pull request from
  a fork gets a comment too. It runs none of the pull request's code.
  The Perf workflow no longer has a Comment job, and for an app in a
  subdirectory, it's named for the directory, as `Perf (apps/blog)`.
- The workflow cancels a pull request's run when a newer push to the
  pull request starts one. Every other run, such as a push's to `main`,
  still runs to the end.

### Fixed

- The workflow compares a pull request with the branch that it targets,
  not the main branch. A pull request into a stable branch, or into
  another pull request's branch, was compared with `main`.

## [0.1.1] - 2026-10-26

### Changed

- The workflow that `rails generate duel:install` writes no longer
  comments on every pull request. By default, it comments only when a
  benchmark fails or Duel couldn't compare, and `c.comment` in
  `.duel.rb` chooses otherwise (`:always` for the old behavior,
  `:results`, or `:never`). The generated `.duel.rb` shows the setting.
- The workflow never edits a comment. It used to update one comment on
  every push, and now posts a new one each time it comments, so the pull
  request keeps every report. When a run wouldn't get a comment of its
  own, the workflow still posts one if its last comment on the pull
  request had another status, so after a failure the first run that
  passes says so.

### Security

- The workflow that `rails generate duel:install` writes no longer gives
  the job that runs a pull request's code the `pull-requests: write`
  permission. The Duel job only reads (`contents: read`, and its
  checkout keeps no credentials), and keeps the report as an artifact
  for a day. A Comment job of its own, which checks nothing out and runs
  none of the app's code, downloads the report and comments with it, for
  a pull request from the same repository.

### Fixed

- With `c.ruby = :version_file`, the workflow installs the bundle for
  the baseline's Ruby too, when it differs from the candidate's. The
  baseline's workers load that bundle, and gems installed for one Ruby
  version don't load on another, so a branch that changed the Ruby's
  minor version failed before it compared anything.

- With a `.ruby-version`, the generated workflow installs the baseline's
  Ruby for every event that compares, not only for a pull request: the
  commit before a push, the last release on a schedule, and where HEAD
  left the main branch for a pull request and a manual run, when its
  `.ruby-version` names another Ruby than HEAD's.

## [0.1.0] - 2026-10-24

The first release. duel-rails is a Duel plugin for Rails apps, open
source under the MIT license. It needs Duel 0.1, duel-activerecord 0.1,
Rails 7.2 or later, and Ruby 3.4 or later.

### Added

- `c.use :rails`: each version of the app boots in the
  `benchmark` environment, from its own tree, and Duel compares a change
  to `app/`, `config/`, `db/`, `lib/`, `Gemfile`, `Gemfile.lock`, or
  `.ruby-version`.
- Each version's workers run its own bundle: its `Gemfile.lock`,
  installed once for the run, before its workers start (Duel's
  `c.prepare(:version)`), on the version's Ruby, and kept installed for
  each lockfile and Ruby. Duel puts its own gems and its plugins' ahead
  of the bundle.
- Each worker's own database (`database:`): a SQLite file, or a
  PostgreSQL or MySQL server from duel-postgresql or duel-mysql. Each
  worker loads its version's schema into it, then the fixtures
  (`fixtures:`) and seeds (`seeds:`) asked for, with Ruby's random
  numbers, and Faker's, seeded first (`seed:`). duel-rails uses
  duel-activerecord, and the database server's plugin, with `c.use`, so
  an app that uses one of them itself first, with options of its own,
  keeps them.
- `duel_request`: a benchmark of a request, sent through the app's whole
  Rack stack without a server, with `params:`, `json:`, and `headers:`,
  and a block to change its Rack environment. It fails on a status
  other than the one expected (`status:`, `200..399` by default). It
  takes Duel's hooks (`setup:`, `before_sample:`, and the rest), as
  `duel` does, and gets its file's hooks, as a benchmark that the file
  defines with `duel` does.
- `Duel::Rails::ROLLBACK`, an `around_iteration` hook that rolls back
  each iteration: for one benchmark
  (`around_iteration: Duel::Rails::ROLLBACK`), a file, or every
  benchmark (`c.around_iteration(&Duel::Rails::ROLLBACK)`). What a
  request writes is rolled back with it, so pinning the connections and
  rolling back aren't measured, and the rollback transaction doesn't
  count in `active_record_transactions`. `rollback: false` sends the
  request without it.
- With a server's database (`database: :postgresql`, `:mysql2`, or
  `:trilogy`), a request benchmark reads the server's statistics only
  as each sample starts and stops, not around every request, because
  the server's plugin says its metrics are costly to read. What pinning
  and rolling back add is learned in each worker and subtracted.
- Jobs that a benchmark enqueues are performed in an `after_iterations`
  hook, and measured with it: after each request, before it's rolled
  back, or after each sample's iterations otherwise. duel-rails's own
  queue is Active Job's adapter while benchmarking, on Rails 7.2, 8.0,
  and 8.1. `jobs: false` leaves jobs out.
- `reset: true` empties every table, and loads the fixtures and seeds
  again, before every sample (Duel's `c.before_sample`), for benchmarks
  that write without rolling back. `Duel::Rails.reset_data` does the
  same from a file's `before_sample` block.
- The `rails_views`, `rails_cache_reads`, `rails_cache_misses`, and
  `rails_cache_writes` metrics, from Rails's notifications, subscribed
  to as each worker opens them and unsubscribed from as it closes them.
  Where the views regressed, the views each version rendered most.
  Active Record's metrics too, from duel-activerecord (`active_record:`,
  `query_time:`).
- `rails generate duel:install`: `.duel.rb`, the `benchmark`
  environment, benchmarks of the app's requests (one for each action,
  however many paths reach it), `duel/boot_duel.rb`, a benchmark of the
  app's boot (`duel_process "boot: the app", "bin/rails", "runner",
  "1"`, whose processes run in the version's `RAILS_ENV`), a GitHub
  Actions workflow, and, in the `Gemfile`'s `development` group,
  `gem "stackprof", platforms: :mri` (for profiles of regressions,
  unless the `Gemfile` has StackProf) and the database server's plugin.
  The `benchmark` environment sets Active Job's queue adapter only in an
  app with Active Job.
- The generated workflow writes Duel's report in Markdown
  (`duel --markdown`) and comments on each pull request with it,
  updating one comment on every push. Duel adds the report to the job's
  summary too. The workflow asks for the `pull-requests: write`
  permission, and an app in a subdirectory of its repository gets a
  comment of its own.
- For an app with a `.ruby-version`, the generated `.duel.rb` sets
  `c.ruby = :version_file`, so each version runs on its own Ruby, and the
  generated workflow also installs the main branch's Ruby for a pull
  request.
- An app in a subdirectory of its repository (a monorepo's): the
  generator writes its workflow at the repository's root, named for the
  app's directory, and run there (`working-directory`).
- `rake duel`, in the app.
- Mutation tested: mutant kills every change to the plugin's code, in
  CI.
- RBS signatures in sig/, checked with Steep.

[Unreleased]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.5.0...HEAD
[0.5.0]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.4.0...duel-rails-v0.5.0
[0.4.0]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.3.2...duel-rails-v0.4.0
[0.3.2]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.3.1...duel-rails-v0.3.2
[0.3.1]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.3.0...duel-rails-v0.3.1
[0.3.0]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.2.0...duel-rails-v0.3.0
[0.2.0]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.1.8...duel-rails-v0.2.0
[0.1.8]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.1.7...duel-rails-v0.1.8
[0.1.7]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.1.6...duel-rails-v0.1.7
[0.1.6]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.1.5...duel-rails-v0.1.6
[0.1.5]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.1.4...duel-rails-v0.1.5
[0.1.4]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.1.3...duel-rails-v0.1.4
[0.1.3]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.1.2...duel-rails-v0.1.3
[0.1.2]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.1.1...duel-rails-v0.1.2
[0.1.1]: https://github.com/sferik/duel-ruby/compare/duel-rails-v0.1.0...duel-rails-v0.1.1
[0.1.0]: https://github.com/sferik/duel-ruby/releases/tag/duel-rails-v0.1.0
