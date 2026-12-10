# Contributing to Duel

Thanks for helping. Duel is small, and means to stay that way: a guard
people can trust to fail only on real regressions.

## The policy Duel serves

Duel's purpose comes from [WebKit's performance policy](https://webkit.org/performance/):

> The way to make a program faster is to never let it get slower.

It's the work of the WebKit project, and Duel owes it everything: the
zero-tolerance stance, that a regression is backed out or fixed at once,
and that no reason, not even cleaner or more correct code, excuses one.
Duel only makes that policy practical for Ruby projects. Changes to Duel
are judged by whether they help a project hold to it.

That means two things above all:

- **No false alarms.** A guard that fails on noise teaches people to
  ignore it, which is worse than no guard. A change that makes Duel
  decide faster, but fail on identical code even rarely, isn't an
  improvement. Show it holds up: run identical trees against each other
  (`--base` and `--candidate` pointing at copies of one tree)
  many times over, under load, and report what you saw.
  `ruby tasks/bias_check.rb 10` compares HEAD with itself ten times and
  sums up every benchmark's ratios across the runs, as the nightly bias
  check does. [Identical code on GitHub-hosted runners](docs/hosted-runners.md)
  records what made identical code measure apart there, and how it was
  found.
- **No missed regressions it could catch.** A change that makes Duel
  quieter by letting real slowdowns through (raising limits, dropping a
  metric, giving up sooner) needs as good a reason as a regression in
  the code it guards.

## Development

```sh
bundle install
bundle exec rake test                     # Minitest, with 100% line, branch and method coverage (CRuby)
bundle exec rake test:parallel            # the same in 3 processes at once, without coverage, as CI runs it
COVERAGE=false bundle exec ruby -Ilib -Itest test/stats_test.rb  # some of the tests
bundle exec mutant run                    # mutation testing (CRuby): every mutant killed
bundle exec rubocop && bundle exec standardrb
bundle exec rake typecheck                # rbs validate, then steep check (CRuby)
bundle exec duel                          # Duel's own benchmarks (duel/), against main
```

Duel guards its own speed with its own benchmarks, in `duel/`. Its
workers are Duel themselves, so each version's code is loaded apart, as
`Subject::Duel` (`duel/subject.rb`), and the Duel that measures is the
candidate's, for both versions.

The signatures in `sig/` ship with the gem, and Steep checks `lib/`
against them strictly (`Steepfile`). `steep/` has signatures for what
Duel uses that has none of its own (Fiddle, StackProf, Rake) or that
RBS's core gets wrong for Duel, only for the check. Where Steep
can't follow the code, a `# steep:ignore` names the diagnostic, below a
comment saying why it's safe.

CI runs the tests on CRuby 3.3, 3.4 and 4.0 and JRuby 10.0 and 10.1, and on
the development versions of CRuby and JRuby, and nightly, TruffleRuby's,
the slowest (development versions may fail without failing the build),
enforces the
coverage (SimpleCov's strict profile, on CRuby 3.4),
runs [mutant](https://github.com/mbj/mutant), checks types (on CRuby 3.3,
3.4 and 4.0), lints, and compares Duel's own benchmarks with the main
branch's (and nightly, with the last release's). Each is a workflow of
its own in `.github/workflows`:

```
test.yml       the tests, on every Ruby, and the coverage
lint.yml       RuboCop and Standard
mutant.yml     mutation testing
typecheck.yml  rbs validate and steep check
perf.yml       Duel's benchmarks against the main branch (nightly, the last release)
plugins.yml    every plugin's tests against Duel as changed (CRuby 3.4)
bias.yml       nightly, identical code compared with itself (see below)
push.yml       a release: signs the gem and pushes it to RubyGems.org
```

When Duel's code changes (`lib/`, `sig/`, `exe/`, the gemspec or the
`Gemfile`), the Plugins workflow runs every plugin's tests against it,
each in its own job, with the servers its tests start installed, so a
change to Duel can't break a plugin unnoticed. Run it by hand (Actions >
Plugins > Run workflow) to check them whatever changed.

The Bias workflow runs nightly (and by hand): it compares the main
branch with itself, ten times for Duel's own benchmarks, and five each
for duel-redis's (whose workers each start a Redis server) and for
`bias/native`'s, a small C extension's (see
[Identical code on GitHub-hosted runners](docs/hosted-runners.md)),
with `tasks/bias_check.rb`. Identical code must compare even, so a run that
reports a regression fails it. Its log ends with every benchmark's
ratio in every run, and how each metric's ratios lean (above 1 is the
candidate slower). Duel calls each run on its own, so a lean that no
one run would call (the candidate faster nearly every time, say) shows
only there: the workflow warns when a metric leans one way more than
chance would have it.

Coverage only shows that code ran, while mutant shows the tests would
notice if it were wrong. It changes Duel's code in small ways (a `>` for a
`>=`, an argument left out, a line removed) and runs the tests that
cover it (each test class declares what it covers, with `cover`): every
change must make one fail. A change that survives is a test missing, or
code that does nothing, which is better removed. Only a change that
can't make a difference (`RUBY_ENGINE` is always `"ruby"` where mutant
runs, say) is marked `# mutant:disable -- why`. `bundle exec mutant
session subject` lists what survived the last run, and `bundle exec
mutant session subject 'Duel::Lane#judge'` shows how.

The end-to-end tests generate small projects and compare them in real
worker processes, so a change to how Duel measures or decides is
exercised for real: add to them when you change either. They're too slow
for mutant, which relies on faster tests of the same code with the
worker processes faked (`test/support/fake_workers.rb`), whose every
measure is exact, so every decision is too: add to those as well.

Duel depends on nothing but Fiddle (Ruby's own gem, for the operating
system's counters), and should keep it that way: it runs inside other
projects' bundles. Anything more (StackProf, for profiles) is optional:
Duel uses it when it's there.

### JRuby on Windows

JRuby on Windows starts processes through Java's process API rather
than Windows's own, and it differs from every other Ruby and system in
the ways below. `Duel::Platform::JRUBY_ON_WINDOWS` says when Duel runs
there. The test jobs for JRuby 10.0 and 10.1 on Windows are the only
ones that run this code, so what runs only there is left out of
coverage (`# simplecov:disable`), and other tests give it the platform
as an option (`starter: Duel::Spawn::ThroughOpen3`,
`jruby_on_windows: true`, `windows: true`) so it runs everywhere else
too. Where JRuby has an issue for one, it's linked here and in the code
that works around it: once JRuby fixes one, a search for its link finds
what can go.

- **`Process.spawn` ignores redirects**
  (https://github.com/jruby/jruby/issues/3116). A file or a pipe given
  as `in:`, `out:` or `err:` gets nothing, so `Spawn::REDIRECTS` is
  false. `Spawn::ThroughOpen3` starts each process through Open3
  instead, and copies its output to its log on a thread of its own.
- **`Process.wait` doesn't wait**
  (https://github.com/jruby/jruby/issues/7515). It returns at once, or
  fails with an error that has no errno, so `Process.detach` doesn't
  wait either, and `Spawn::WAITS` is false. A `Spawn::Child` started
  through Open3 is waited for on the thread that Open3 gives instead,
  and the tests don't wait for a process there
  (`assert_still_to_wait_for`). Where either of these is false,
  `Spawn::STARTER` is `Spawn::ThroughOpen3`.
- **Open3 uses the JVM's environment**
  (https://github.com/jruby/jruby/issues/8680). A child gets the JVM's
  own environment, not `ENV`, and `unsetenv_others` is ignored.
  `Spawn.open3` passes `ENV` with the given variables over it, each
  under `ENV`'s own spelling of its name (`Path`, not `PATH`, as
  JRuby's `PATH` doesn't replace `Path`,
  https://github.com/jruby/jruby/issues/8951), and unsets the rest
  itself for `unsetenv_others`. Open3 also runs only an `.exe` found by
  name, and Java takes the quotes out of an argument
  (https://github.com/jruby/jruby/issues/8945), so `Spawn.program`
  finds the program by `PATH` and `PATHEXT` (a `.bat` file, such as
  `gem` or `bundle`), runs a shell string with `cmd.exe /c`, and quotes
  each argument as Windows takes them (`Spawn.quote`).
- **`system` ignores `out:` and `err:`, and `IO.popen` ignores
  `err:`** (https://github.com/jruby/jruby/issues/10081). Duel runs
  such commands through `Spawn.open3` and reads their output instead
  (`Spawn.kill_tree`'s `taskkill`, `Rubies#engine`, `Memory.command`).
- **`Process.spawn` splits an argument at its spaces.** A process
  benchmark's Ruby process gets its environment, its directory and its
  log on the first line of its input, not as an argument
  (`ProcessSample#start`).
- **There are no Unix sockets.** A worker connects to the runner on a
  port of 127.0.0.1's (`Control`), and `Duel.unix_sockets?` is false,
  so the plugins start their servers on ports (`w.free_port`).
- **`IO.select` and `wait_readable` don't tell when a pipe is
  ready.** `IO.select` takes Open3's pipe for readable before it is
  (https://github.com/jruby/jruby/issues/5765), and on JRuby 10.0,
  `wait_readable` never does. A process benchmark's replies are read
  on a thread, which is waited for until the timeout
  (`ProcessSample#run`).
- **`flock` raises a `NullPointerException`.** Locking a file that
  another process holds raises `Java::JavaLang::NullPointerException`,
  not `false`, so `Lock.lock` takes it for a lock held (`Lock::HELD`).
- **`KILL` has no name.** `Signal.signame(9)` raises, though
  `Signal.list["KILL"]` is 9
  (https://github.com/jruby/jruby/issues/10080). (On every system,
  JRuby's `Signal.signame` raises for a number it has no name for,
  where CRuby's returns `nil`.) `ProcessSample.why` names such a signal
  by its number.
- **A process that ended raises `EPERM`.** `Process.kill` raises
  `Errno::EPERM` for it, not `Errno::ESRCH`, and `Spawn::Child` takes
  both for a process that's gone (`Child::GONE`).
- **`jruby.exe` starts the JVM as a separate process.** It starts
  `javaw.exe` and waits for it, so what Duel spawned isn't what runs
  Ruby. `Rubies#launch` asks `jruby -Xcommand` for the JVM's own
  command, and Duel runs that, so the process it measures, waits for
  and kills is the JVM. A process benchmark's own command that starts
  JRuby is still measured as that command's process.
- **The JVM's CPU time is Windows's, in ticks of 15.6 ms.** `Clock`
  reads Windows's cycles there (`CycleClock`), as on CRuby. Reading
  them through Fiddle allocates, so allocated bytes are read inside CPU
  time rather than around it (`Worker::BUILT_IN`).
- **`File.realpath` doesn't resolve a symbolic link.** The tests of a
  project reached through a link skip there
  (`skip_links_on_jruby_on_windows`).

## Plugins

This repository holds Duel's plugins too, each in a directory of its
own under `plugins/`:

```
.                     Duel itself (duel.gemspec, lib/, test/, duel/, ...)
plugins/activerecord  duel-activerecord
plugins/gvl           duel-gvl
plugins/memcached     duel-memcached
plugins/mysql         duel-mysql
plugins/postgresql    duel-postgresql
plugins/rails         duel-rails
plugins/rank          duel-rank
plugins/redis         duel-redis
plugins/retained      duel-retained
```

Each plugin is a gem of its own, released on its own, and its directory
is a project of its own: its gemspec, `Gemfile`, `Rakefile`, tests,
signatures and `Steepfile`, mutant, RuboCop and Standard configuration,
benchmarks (`duel/` and `.duel.rb`), README, changelog and license. Its
`Gemfile` takes Duel from this repository (`path: "../.."`), and
duel-rails takes duel-activerecord from `plugins/activerecord`, so a
plugin is always tested against the Duel next to it. Duel's own tasks
and configuration leave `plugins/` out: its tests, coverage, mutant,
Steep, RuboCop and Standard see only Duel.

To work on a plugin, run everything from its directory:

```sh
cd plugins/redis
bundle install
bundle exec rake test                     # its tests, with 100% coverage (CRuby)
bundle exec rubocop && bundle exec standardrb
bundle exec rake typecheck                # steep check (CRuby)
bundle exec mutant run --since main       # mutation testing of what changed
bundle exec duel                          # its benchmarks, against main
```

Duel works from a subdirectory: the baseline is a checkout of the whole
repository, and Duel uses its `plugins/redis`. `bundle exec rake
plugins` at the root runs every plugin's default task (its tests), each
in its own bundle, and `bundle exec rake plugins:redis` one plugin's.
Some plugins' tests start servers of their own, so they need them
installed: `redis-server`, `memcached`, PostgreSQL (with
`pg_stat_statements`) or MySQL.

Each plugin has one workflow, `.github/workflows/plugin-redis.yml` and
so on, with its tests, lint, types, mutation testing and benchmarks. It
runs only when something in the plugin's directory changes (duel-rails's
when duel-activerecord's does too), and Duel's own workflows don't run
when only plugins change. The Plugins workflow (`plugins.yml`) runs
every plugin's tests when Duel's code changes instead.

## Releasing

Duel and its plugins are released together, all ten gems at one
version. Prepare the release in one command:

```sh
bundle exec rake "release:bump[0.2.0]"    # RELEASE_DATE=2026-11-02 for a date other than today
```

It sets the version in all ten version files, and in each changelog
moves what's under `[Unreleased]` into a new section dated today (a
gem with no entries gets a line saying it had no changes of its own),
and links it at the bottom. A plugin's requirement of Duel (or of
duel-activerecord) that the new version wouldn't satisfy becomes
`~> 0.2`. And it sets every pin of Duel's version to the new one: in
the reusable workflows (`.github/workflows/duel*.yml`), which install
exactly the release they're from, in `docs/ci.md`, with its copies of
what `duel init` writes and its calls of those workflows, and in
`docs/json.md`'s example report. It only loosens a requirement: to
raise one, where a plugin needs what's new in Duel's release, change
its gemspec yourself. A plugin's first release is the exception: its
changelog's `[Unreleased]` link can't compare with a release yet (it
links the plugin's commits, say), so the bump links its tag instead,
and it requires the release it's made with (`~> 0.2.0`), since it may
use what's new in it. Review the changes, commit and push them to main,
then:

```sh
bundle exec rake release:all:dry_run      # or DRY_RUN=1 bundle exec rake release:all
bundle exec rake release:all
```

Both check everything first, and list every problem they find:

- every gem's version is Duel's (`lib/duel/version.rb` and each
  plugin's `lib/duel/<plugin>/version.rb`)
- every plugin's requirement of Duel (and duel-rails's of
  duel-activerecord) admits that version
- every pin of Duel's version, in the reusable workflows and the docs,
  names that version
- every changelog has a section for it dated today (or `RELEASE_DATE`),
  a link for it, and nothing under `[Unreleased]`
- the working tree is clean, on main, and at origin's main
- none of the release's tags (`v0.2.0`, `duel-redis-v0.2.0` and so on)
  exists, here or on origin
- every gem builds (`gem build`), as itself at that version, with no
  file that isn't its own (tracked by Git in its directory, and for
  Duel's, none of a plugin's)

The dry run stops there. `rake release:all` asks before it goes on
(`FORCE=1`, or `CI`, to skip the question), then makes an annotated
tag for each gem on HEAD and pushes them to origin. It pushes each tag
on its own, since GitHub runs no workflow for the tags of a push of
more than three. Each tag runs the push workflow for its gem, as below,
so the ten gems are built, signed and pushed in parallel.

A single gem can still be released on its own. For Duel, update its
version (`lib/duel/version.rb`) and its changelog (a dated heading for
the release, and its link at the bottom), commit, then:

```sh
bundle exec rake release
```

It builds the gem, tags the release (`v0.1.0`, say) and pushes the tag.
The tag runs the push workflow (`.github/workflows/push.yml`), which
builds the gem again, signs it with Sigstore, pushes it to RubyGems.org
with that attestation (trusted publishing: no API key) and makes the
GitHub release.

A plugin is released the same way, from its directory: update its
version (`lib/duel/redis/version.rb`, say) and its changelog, commit,
then run `bundle exec rake release` in `plugins/redis`. Its tags name
the plugin (`duel-redis-v0.1.0`), so they never clash with Duel's, and
its own `--base last-release` finds them (`c.release_tags` in its
`.duel.rb`). The tag runs the plugins' push workflow
(`.github/workflows/plugin-push.yml`), which does for the plugin what
the push workflow does for Duel.

A new plugin's gem isn't on RubyGems.org yet, so nothing there trusts
the plugins' push workflow to push it. Before its first release, add a
pending trusted publisher for it on RubyGems.org: the gem's name
(`duel-rank`, say), the repository `sferik/duel-ruby`, the workflow
`plugin-push.yml` and the environment `rubygems.org`. Without one, its
tag's push fails, and the other gems go out without it.

## License

By contributing, you agree that your contributions are licensed under
Duel's [MIT license](LICENSE).
