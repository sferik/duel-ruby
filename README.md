# ⚔️ Duel: Performance regression guards for Ruby

[![Duel](https://raw.githubusercontent.com/sferik/duel-ruby/duel/badge/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/perf.yml)
[![Test](https://github.com/sferik/duel-ruby/actions/workflows/test.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/test.yml)
[![Lint](https://github.com/sferik/duel-ruby/actions/workflows/lint.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/lint.yml)
[![Mutant](https://github.com/sferik/duel-ruby/actions/workflows/mutant.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/mutant.yml)
[![Typecheck](https://github.com/sferik/duel-ruby/actions/workflows/typecheck.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/typecheck.yml)
[![Plugins](https://github.com/sferik/duel-ruby/actions/workflows/plugins.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugins.yml)
[![Gem Version](https://badge.fury.io/rb/duel.svg)](https://rubygems.org/gems/duel)

Duel runs your benchmarks on two versions of your code side by side and fails
if the new code is slower. Add it to your app's CI and it will prevent your
code from becoming slower.

```sh
$ duel
Comparing 12 benchmarks, 2 at a time: baseline /src/.3f9c2a1b against candidate /src/my_parser (slower: a 99.0% interval above 1.02, over 12 worker processes of each version)
  parse: a small document                            0.6s n=412    cpu 0.998 [0.991, 1.006] same  allocations 20
! parse: a large document                            1.1s n=9      cpu 1.081 [1.062, 1.097] slower  allocations 5790
...
REGRESSION parse: a large document: worse cpu in every measurement
  cpu: 112.4µs → 121.5µs an iteration (1.08x)
12 benchmarks in 14s: 1 regressed, 0 faster, 0 errors, 0 with a timing too close to the limit to settle
```

## Never slower

Duel exists to enforce a policy that the WebKit project sets out on its
[Performance](https://webkit.org/performance/) page:

> The way to make a program faster is to never let it get slower.
>
> We have a zero-tolerance policy for performance regressions. If a patch
> lands that regresses performance according to our benchmarks, then the
> person responsible must either back the patch out of the tree or drop
> everything immediately and fix the regression.
>
> Common excuses people give when they regress performance are, "But the
> new way is cleaner!" or "The new way is more correct." We don't care.
> No performance regressions are allowed, regardless of the reason. There
> is no justification for regressing performance. None.

WebKit backs those words with its benchmarks, and with the discipline to
treat a slowdown as seriously as a broken build. Duel brings that idea
to Ruby. If you adopt the policy, Duel tells a pull request that it made
your code slower before the pull request is merged. All credit for the
idea belongs to the WebKit project, and any shortcomings in carrying it
out are Duel's.

## Install Duel

1. Add Duel to the `development` group of your `Gemfile`:

   ```ruby
   # Gemfile
   group :development do
     gem "duel"
   end
   ```

2. Run `bundle install`.

3. Set Duel up in your project:

   ```sh
   bundle exec duel init
   ```

   It adds StackProf to your `Gemfile`, for profiles of regressions, so
   run `bundle install` again.

Duel needs Ruby 3.3 or later. It runs on Linux, macOS and Windows, on
CRuby and JRuby 10 (and on Linux, TruffleRuby).

### Windows

Duel runs on Windows with CRuby and JRuby 10. Its plugins run there on
CRuby, and start their servers (MySQL, PostgreSQL, Redis, memcached) on
a port of 127.0.0.1's rather than on a Unix socket. A few things work
differently:

- **CPU time** is the cycles Windows charged the thread or the process,
  as its own CPU times move in ticks of 15.6 ms, longer than a sample
  takes. There are no instruction counts, so CPU time judges alone.
- **A process benchmark** measures its own process's CPU time and peak
  memory, but not that of the processes it starts, as Windows keeps no
  account of a child's for its parent.
- **Stopping:** Windows can send a process no signal but to kill it,
  so a resource's processes are killed as it stops. An `at_stop` block
  can ask one to stop first.
- **JRuby** starts its JVM in a process of its own there (`jruby.exe`
  starts `javaw.exe`), so Duel starts each worker's JVM itself, and a
  process benchmark's of `ruby:` code, with the command `jruby -Xcommand`
  prints: what it measures and stops is the JVM. (A process benchmark of
  a command of its own that starts JRuby is measured as that command's
  process, not the JVM it starts.) JRuby has no Unix sockets there, so a
  worker talks to the runner over a port of 127.0.0.1's, and its spawn
  redirects no output, so Duel starts processes through Open3, copying
  their output to their logs.

The workflow that `duel init` writes runs on Linux, and Duel's reusable
one on Linux or macOS.

### Set up a project

`duel init` sets Duel up in a gem or an app, and writes the following:

| File | What it's for |
|---|---|
| `.duel.rb` | Duel's configuration (where the project has one in `.config/` already, it's kept there). It builds a project that has an `ext/` directory with `rake compile`, and runs each version on its own Ruby when the project has a `.ruby-version`. Without a gemspec to name the library, it names the only file in `lib/`, or leaves the library for you to set. See [Configure Duel](docs/configuration.md). |
| `duel/<library>_duel.rb` | An example benchmark to replace with your own, with advice on writing benchmarks that tell a regression from noise. See [Write a benchmark](#write-a-benchmark). |
| `.github/workflows/perf.yml` | A short GitHub Actions workflow that calls Duel's reusable one (see [Call Duel's reusable workflows](docs/ci.md#call-duels-reusable-workflows)), with `perf-comment.yml`, which comments on a pull request, and `perf-label.yml`, which runs for the label that [accepts a regression](docs/ci.md#accept-a-regression-with-a-label). With `--standalone`, they're the whole workflows in [Run Duel in CI](docs/ci.md#catch-slow-creep). For a project in a subdirectory of its repository, the workflow is at the repository's root, named after the subdirectory, and runs in it. |
| `Rakefile` | If there is one, `duel init` adds Duel's Rake task to it, as `rake duel`. See [Run Duel in CI](#run-duel-in-ci). |
| `Gemfile` | Unless it mentions StackProf already, `duel init` adds `gem "stackprof", platforms: :mri` to its `development` group (or, without one, to its end), so Duel can show where a regression spent its extra time. StackProf runs on CRuby only, so the gem isn't installed on JRuby or TruffleRuby. |

`duel init` doesn't overwrite a file that exists. To overwrite it, use
`--force`. To see what `duel init` would do without writing anything,
use `--dry-run`. For a badge in your README that turns red when Duel
fails a push, use `--badge` (see
[Show that a project is guarded](#show-that-a-project-is-guarded)).
To write the whole workflows, to change as you like, rather than short
ones that call Duel's reusable workflows, use `--standalone` (see
[Run Duel in CI](docs/ci.md)).
When it's done, `duel init` lists the next steps.

For a Rails app, use
[duel-rails](https://github.com/sferik/duel-ruby/tree/main/plugins/rails)
instead: add it to your `Gemfile`, and run
`bin/rails generate duel:install`.

### Adopt Duel with an agent

[AGENT_PROMPT.md](AGENT_PROMPT.md) is a prompt that tells a coding agent
how to add Duel to your project. The agent does the following:

* Picks the code that's worth guarding.
* Writes benchmarks that don't vary from run to run.
* Checks that the benchmarks pass against the unchanged code, and that
  they catch a deliberate slowdown.
* Adds the CI workflow.
* Shows Duel's badge with the README's other badges, kept by a job of
  the workflow that turns it red when Duel fails a push.

To use the prompt, paste it into the agent, or point the agent at the
file. The prompt also ships with the gem. After you install Duel, it's
in the directory that `bundle info duel --path` prints.

## Write a benchmark

By convention, add benchmarks in files named `*_duel.rb` in the `duel/`
directory.

```ruby
# duel/parser_duel.rb
duel "parse: a small document" do
  MyParser.parse("[1, 2, 3]")
end
```

Duel times the block that you pass to `duel`, and runs it as many times
as a sample needs. To do work that you don't want timed, put it in a
`once` block. Duel runs it once, the first time that the benchmark runs,
before it measures anything:

```ruby
duel "parse: a large document" do
  once { @input = File.read("test/fixtures/large.json") } # not timed
  MyParser.parse(@input)                                  # timed
end
```

If your code handles many items at once, give the block a parameter.
Duel then runs the block once per sample, and passes it the number of
iterations. To prepare each sample's work without timing it, wrap the
preparation in `untimed`, which pauses measuring:

```ruby
duel "queue: drain the queue" do |n|
  queue = untimed { MyQueue.new(Array.new(n) { |i| i }) } # not timed
  queue.drain                                             # timed
end
```

Benchmarks can do much more, such as run code around their samples or
iterations, undo what each iteration changes, and time a whole process,
such as your app's boot. For more information, see
[Write benchmarks](docs/benchmarks.md).

Where your code picks one of several ways to do the same work, fastest
first, such as a list of backends, the [duel-rank](plugins/rank)
plugin's `duel_rank` and `duel rank` check that order in one tree, and
fail when a later entry is faster than an earlier one.

### Keep your existing benchmarks

You don't have to rewrite your benchmarks to use Duel. If you already
have benchmark-ips, benchmark-memory or `Benchmark.bm` scripts,
[duel-benchmark](https://github.com/dblock/duel-benchmark) runs them as
Duel benchmarks, unchanged: add its gem to your `Gemfile`, and give it
your scripts with `c.use :benchmark, scripts: 'bench/**/*.rb'` in
`.duel.rb`.

## Run Duel

Run `duel` from your project's root. By default, it compares your
working tree with the commit where `HEAD` left the main branch:

```sh
duel                       # against where HEAD left the main branch
duel --base v1.4.0         # against any git ref
duel --base last-release   # against the newest release tag before HEAD
duel --filter "^parse:"    # only benchmarks whose names match (a regular expression)
duel --exclude "huge"      # but not those whose names match
duel --list                # only say which benchmarks it would measure
duel --file perf/one.rb    # only what's in a file, whichever .duel.rb names
duel -e 'MyGem.parse("a=1")'  # only a benchmark of this code
duel --base ../old         # against a tree on disk, already built
duel --candidate ../new    # a tree on disk, already built, against the baseline
```

A `--file` that defines no benchmark, such as any Ruby script, is
measured whole, in processes of its own. `duel runtimes` takes `--file`
too, and so does a plugin's `duel rank`. With `-e`, the code is the body
of a benchmark, which each version runs with its library loaded. For more information, see
[Compare on one file](docs/runtimes.md#compare-on-one-file).

`--list` prints the name of each benchmark that the same command without
it would measure, a tab, and the file that defines it, and measures
nothing. Those go to standard output, one to a line, and anything else
that Duel says goes to standard error, so `duel --list | cut -f1` is the
names alone. It loads the benchmarks, so it builds your project first,
but never the baseline.

To see every option, such as `--processes`, `--timeout`, and `--limit`,
run `duel --help`. To write the report in Markdown too, use
`--markdown`. For more information, see
[Report on a pull request](#report-on-a-pull-request). To write it as
JSON, for a program to read, use `--json`. For more information, see
[Read Duel's report as JSON](docs/json.md).

Duel runs one comparison at a time in a project, because two runs would
share the project's `tmp/duel` directory and its baseline's checkout. A
second run fails and names the process that's running the first. A run
that crashes leaves nothing behind that blocks the next run.

Where it's hard to pass options, such as behind a Rake task or in a CI
expression, set environment variables instead. Each is `DUEL_` and the
option's name, for `--base`, `--candidate`, `--filter`, `--exclude`,
`--ruby`, `--runtime`, and each option that `.duel.rb` can set too (see
[Set a run's settings](docs/configuration.md#set-a-runs-settings)):

| Variable | Option |
|---|---|
| `DUEL_BASE` | `--base` |
| `DUEL_CANDIDATE` | `--candidate` |
| `DUEL_FILTER` | `--filter` |
| `DUEL_EXCLUDE` | `--exclude` |
| `DUEL_RUBY` | `--ruby` |
| `DUEL_RUNTIME` | `--runtime` |
| `DUEL_LIMIT`, `DUEL_CONFIDENCE`, `DUEL_JOBS`, `DUEL_PROCESSES`, `DUEL_TIMEOUT`, `DUEL_TIME_LIMIT`, `DUEL_MEMORY_LIMIT`, `DUEL_WARM` | `--limit`, `--confidence`, `--jobs`, `--processes`, `--timeout`, `--time-limit`, `--memory-limit`, `--warm` |
| `DUEL_FORCE=1` (or `true`) | `--force` (`0` or `false` is off, and anything else fails) |

An option on the command line takes precedence over its variable,
which takes precedence over `.duel.rb`, and an empty variable counts as
unset.

For where the baseline comes from, how Duel checks it out and builds it,
and how it compares a project in a subdirectory of its repository, see
[Where the baseline comes from](docs/how-it-works.md#where-the-baseline-comes-from).

### Test on other Rubies and JITs

Name the runtimes that your code runs on in `.duel.rb`:

```ruby
Duel.configure do |c|
  c.runtime :interpreter, jit: :none
  c.runtime :yjit, jit: :yjit
  c.runtime :zjit, jit: :zjit
  c.runtime :jruby, ruby: "jruby-10.1.3.0"
end
```

`duel --runtime zjit` catches regressions on one of them, and
`duel runtimes` says how much slower or faster your code is on each than
on the first. For more information, see
[Test on Ruby runtimes](docs/runtimes.md).

### Timeouts and exit status

A benchmark that hangs, or that waits on a server that died, doesn't
hang the run. If a worker takes more than a minute (five on JRuby and
TruffleRuby) to load or to answer, Duel stops the worker and reports the
benchmark as an error. To change the limit, use `--timeout`.

A run measures for two hours at most, not counting the builds, but
counting the half minute Duel waits before it measures a benchmark that
looked worse again. Past that, Duel starts no more measurements, and
one that's still going stops after the sample that it's taking, as if
it hadn't started. A benchmark that it hasn't
measured yet fails as an error, and a benchmark that looked worse, but
that Duel hasn't measured again as often as it usually does, fails if it
was worse in every measurement so far. So a run that's cut short never
passes a regression. The report says what was left undone. To change
the limit, use `--time-limit SECONDS`. A run usually takes this long only
when some benchmark is slow to settle, such as one that starts processes
of its own, so making it quicker is the better fix.

`duel` exits with one of the following statuses:

| Status | Meaning |
|---|---|
| `0` | Nothing got slower, or there was nothing to compare. |
| `1` | Something got slower, or a benchmark failed. |
| `2` | Duel couldn't compare. |
| `3` | Something got slower outside a merge request on GitLab CI, or a pull request on Buildkite, where only a merge request or pull request fails ([`c.fail_on`](docs/configuration.md#fail-only-a-pull-request)). The job that `duel init --gitlab` writes lets it fail, as a warning, as does the step that `duel init --buildkite` writes. |

## Run Duel in CI

Run `bundle exec duel` as a step in your CI job. Its exit status passes
or fails the job, and its output shows what got slower, by how much, and
where the extra time went. For example, on GitLab:

```yaml
duel:
  script: bundle exec duel
  variables:
    GIT_DEPTH: 0 # the baseline comes from history
```

`duel init --gitlab` writes GitLab CI jobs for you, which compare a
merge request with the branch it targets and comment on it. See
[Run Duel on GitLab CI](docs/ci.md#run-duel-on-gitlab-ci). And
`duel init --buildkite` writes a Buildkite pipeline. See
[Run Duel on Buildkite](docs/ci.md#run-duel-on-buildkite).

To run Duel from Rake, define a task with `Duel::RakeTask`. Any
arguments after the task's name are passed to `duel`, and the task
exits with `duel`'s status:

```ruby
require "duel/rake_task"
Duel::RakeTask.new(:perf)
Duel::RakeTask.new(:perf_since_release, "--base", "last-release")
```

`duel init` writes a GitHub Actions workflow,
`.github/workflows/perf.yml`, and a second one,
`.github/workflows/perf-comment.yml`, that comments on a pull request,
a fork's too. It compares each pull request with the
branch that it targets, each push to `main` with the commit before it, and, on a
schedule, your last release, to catch slow creep. It also comments on a
pull request with Duel's report when a benchmark fails. For the
workflow, and for a branch that upgrades Ruby, see
[Run Duel in CI](docs/ci.md).

### Report on a pull request

On GitHub Actions, Duel adds its report to the job's summary, in
Markdown, whatever the outcome: a comparison, nothing to compare, or an
error. To write the same Markdown to a file, for example to post it as a
comment, use `--markdown`:

```sh
duel --markdown tmp/duel.md
```

The report is short. In view, it has the verdict, the two commits that
Duel compared (bare, so GitHub links them), and how the baseline was
chosen. When a benchmark fails, a table shows what got worse and by how
much, or the error, and the frame where the most extra CPU time went.
Everything else is collapsed: each regression explained as it is in the
terminal, every benchmark's timings, the timings too close to call, the
verdicts across the board, each version's Ruby when they differ, and
how Duel decides. So the report stays short with hundreds of
benchmarks:

````markdown
### 🔻 Duel: 1 benchmark failed

Compared 8e4d0b7 with 3f9c2a1 (where HEAD left `origin/main`).

| Benchmark | Failure | Most extra CPU in |
|---|---|---|
| `parse: a large document` | instructions +7.1%, cpu +8.1%, allocations 5790 → 5791 | `MyParser::Lexer#next_token` +6.8% |

<details>
<summary>Details: 12 benchmarks in 14s</summary>

**`parse: a large document`**: worse instructions, cpu, allocations in every measurement

```text
instructions: 1.521e+06 → 1.629e+06 an iteration (1.07x)
cpu: 112.4µs → 121.5µs an iteration (1.08x)
allocations: 5790 → 5791 an iteration
where the extra CPU went (as a share of the baseline's: in each frame itself, and with what it called):
   +6.8%   +7.1%  MyParser::Lexer#next_token
   +0.4%   +0.4%  String#byteslice
```

| Benchmark | Verdict | Timings (ratio [interval]) | Counts an iteration |
|---|---|---|---|
| `parse: a large document` | **regressed** | instructions 1.071 [1.069, 1.073] slower<br>cpu 1.081 [1.062, 1.097] slower | allocations 5790 → 5791 |
| `parse: a short line` | same | instructions 1.000 [1.000, 1.000]<br>cpu 1.002 [0.992, 1.017] |  |

...

</details>
````

When every benchmark passes, the heading says `🟢 Duel: 100% of
benchmarks passed`, and only the commits are in view. When a benchmark
was faster in every measurement too, as surely as a regression is
slower before it fails, the heading is extra green, `💚 Duel: 100% of
benchmarks passed, 1 faster`, and a table says by how much. A timing too
close to the limit to call doesn't fail the run, and is in the details.
A benchmark that the baseline can't run (a new one, say) is skipped, and
the heading counts it. A run that has nothing to compare, or no release
to compare against, says so under ⬜, and one that couldn't compare
says why under 🔻. One whose failures the pull request's label accepted
(see [`c.accept_label`](docs/configuration.md#accept-a-regression-with-a-label))
says so under 🟡. On a pull request, GitHub Actions checks out a commit
that merges it with the branch it targets, which isn't in the pull
request, so the report names the pull request's own commit, "merged
with `main`".

The workflow that `duel init` writes posts this report as a comment on
the pull request when a benchmark fails, or when Duel couldn't compare.
After such a comment, the first run that passes posts one more, so the
last comment is never stale. It never edits a comment, so the pull
request keeps every report. To comment on every run, on every result
but nothing to compare, on failures and on benchmarks that got faster,
only on benchmarks that got faster, or never, set
[`c.comment`](docs/configuration.md#choose-when-to-comment-on-a-pull-request)
in `.duel.rb`. For more information, see
[Comment on a pull request](docs/ci.md#comment-on-a-pull-request).

In a project where people push to `main` directly, set
[`c.fail_on = :pull_requests`](docs/configuration.md#fail-only-a-pull-request)
to pass a regression in a push, with a warning, and comment on the
pushed commit with the report instead. To compare each push with the
last commit that passed, instead of the commit before it, so that small
slowdowns add up until they fail a push, set
[`c.push_base = :last_passed`](docs/configuration.md#compare-a-push-with-the-last-commit-that-passed).
To accept a regression that's on purpose, label the pull request, as
[`c.accept_label`](docs/configuration.md#accept-a-regression-with-a-label)
says.

### Show that a project is guarded

To show that Duel guards your project, add its badge to your README,
next to your other badges. With the job that `duel init --badge` adds to
its workflow, the badge turns red when Duel fails a push to your default
branch, and links to your Perf workflow's runs. Replace `OWNER/REPO`
with your repository's:

```markdown
[![Duel](https://raw.githubusercontent.com/OWNER/REPO/duel/badge/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/perf.yml)
```

Until the first push that Duel compares, there's no badge to show, so
write a placeholder first, with
`bundle exec duel badge duel/badge --placeholder` (`duel init --badge`
offers to). See
[Show whether the last push passed](docs/ci.md#show-whether-the-last-push-passed)
for how the job keeps it. Without the job, use Duel's own badge, which
is always green, linked to your Perf workflow's runs too:

```markdown
[![Duel](https://raw.githubusercontent.com/sferik/duel-ruby/main/assets/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/perf.yml)
```

For a project in a subdirectory of its repository, the workflow is
`perf-<its path>.yml` (`perf-gems-parser.yml`, say). On GitLab CI, link
to its pipelines (`https://gitlab.com/OWNER/REPO/-/pipelines`). Projects
using Duel are listed in [USERS.md](USERS.md): add yours with a pull
request.

## Plugins

A plugin packages what a server or a library needs, such as a server for
each worker, hooks, and metrics, for any project to use. The following
plugins are available:

| Plugin | Build | What it adds |
|---|---|---|
| [Rails](https://github.com/sferik/duel-ruby/tree/main/plugins/rails) | [![duel-rails](https://github.com/sferik/duel-ruby/actions/workflows/plugin-rails.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-rails.yml) | For a Rails app: each version booted like production, with its own bundle and database, and benchmarks of its requests, judged on its queries, views, and cache use too. |
| [ActiveRecord](https://github.com/sferik/duel-ruby/tree/main/plugins/activerecord) | [![duel-activerecord](https://github.com/sferik/duel-ruby/actions/workflows/plugin-activerecord.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-activerecord.yml) | The queries, transactions, and records that each benchmark took, from Active Record's notifications (for example, an N+1), with any database. |
| [PostgreSQL](https://github.com/sferik/duel-ruby/tree/main/plugins/postgresql) | [![duel-postgresql](https://github.com/sferik/duel-ruby/actions/workflows/plugin-postgresql.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-postgresql.yml) | A PostgreSQL server for each worker, and the queries, rows, blocks, and time that each benchmark took of it, by statement. |
| [MySQL](https://github.com/sferik/duel-ruby/tree/main/plugins/mysql) | [![duel-mysql](https://github.com/sferik/duel-ruby/actions/workflows/plugin-mysql.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-mysql.yml) | A MySQL server for each worker, and the queries, rows (returned and examined), and time that each benchmark took of it, by statement. |
| [Redis](https://github.com/sferik/duel-ruby/tree/main/plugins/redis) | [![duel-redis](https://github.com/sferik/duel-ruby/actions/workflows/plugin-redis.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-redis.yml) | A Redis server for each worker, and the Redis CPU time, commands, and round trips that each benchmark took. |
| [Memcached](https://github.com/sferik/duel-ruby/tree/main/plugins/memcached) | [![duel-memcached](https://github.com/sferik/duel-ruby/actions/workflows/plugin-memcached.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-memcached.yml) | A memcached server for each worker, and the operations, misses, and bytes that each benchmark took of it. |
| [GVL](https://github.com/sferik/duel-ruby/tree/main/plugins/gvl) | [![duel-gvl](https://github.com/sferik/duel-ruby/actions/workflows/plugin-gvl.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-gvl.yml) | How long the threads of a benchmark with threads of its own waited for the GVL, on CRuby. |
| [Retained](https://github.com/sferik/duel-ruby/tree/main/plugins/retained) | [![duel-retained](https://github.com/sferik/duel-ruby/actions/workflows/plugin-retained.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-retained.yml) | The objects that each benchmark left alive (for example, a leak, or a cache that grows with every call), on CRuby. |
| [Rank](https://github.com/sferik/duel-ruby/tree/main/plugins/rank) | [![duel-rank](https://github.com/sferik/duel-ruby/actions/workflows/plugin-rank.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-rank.yml) | `duel rank`, which checks an order your code claims, fastest first (for example, the backends it prefers), in one version: it fails where a later alternative is faster than an earlier one. |
| [ruby-bench](https://github.com/sferik/duel-ruby/tree/main/plugins/ruby-bench) | [![duel-ruby-bench](https://github.com/sferik/duel-ruby/actions/workflows/plugin-ruby-bench.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-ruby-bench.yml) | `duel ruby-bench`, which compares Ruby runtimes and JITs on [ruby-bench](https://github.com/ruby/ruby-bench), the suite that YJIT and ZJIT are measured on, with no benchmarks of your own. |

To use a plugin, add its gem to your `Gemfile`, and call `c.use` in
`.duel.rb` with the plugin's name and any of its options:

```ruby
# .duel.rb
Duel.configure do |c|
  c.use :redis
  c.use :activerecord, query_time: true
end
```

For what `c.use` does, and how a plugin's options work, see
[Use plugins](docs/configuration.md#use-plugins). To write your own
plugin, see [Write a Duel plugin](docs/plugins.md).

## Learn more

The [Duel guide](docs/README.md) covers the rest:

- [Write benchmarks](docs/benchmarks.md): hooks, undoing each
  iteration, sharing code, giving both versions the same work, choosing
  what a benchmark is judged on, and benchmarking a whole process.
- [Configure Duel](docs/configuration.md): `.duel.rb`, preparing each
  worker and each version, each version's own Ruby, your own metrics,
  and plugins.
- [Run Duel in CI](docs/ci.md): the GitHub Actions workflow, slow creep,
  and comments on pull requests.
- [How Duel works](docs/how-it-works.md): how it tells a regression from
  noise, what it measures, profiles, where the baseline comes from, and
  JIT compilers.
- [Troubleshooting](docs/troubleshooting.md): what to do when Duel
  can't compare, or reports what you don't expect.
- [Write a Duel plugin](docs/plugins.md): plugin conventions, hooks,
  metrics, and tests.
