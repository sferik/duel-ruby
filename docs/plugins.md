# Write a Duel plugin

A plugin packages what [Duel](../README.md) needs for a server or a
library, such as a server for each worker, hooks, and metrics, so that
any project can use it. This document describes
how to write a plugin and how to test it. For the plugins that are
available, and how to use one, see [Plugins](../README.md#plugins).

## Plugin conventions

By convention, a plugin is a gem named `duel-` and what it's for, such
as `duel-redis`. A project uses it by name, with `c.use :redis` in
`.duel.rb`, which requires `duel/redis`. So the plugin's file is
`lib/duel/redis.rb`, and it registers the plugin under the same name,
`:redis`.

The plugin's module registers itself with `Duel.plugin`, and defines
`configure`, which `c.use` calls with the configuration and the options
that it's given. `configure` calls `c.prepare`, `c.in_worker`,
`c.metric`, and the hooks (`c.before_sample`, say), the same way that
any `.duel.rb` does, and returns what the project's tests or benchmarks
might want, such as the plugin's own connection to its server:

```ruby
# lib/duel/redis.rb
require "duel"

module Duel
  module Redis
    Duel.plugin(:redis, self)

    # Configures Duel for the plugin: c.use :redis, server: "redis-server"
    def self.configure(config, server: "redis-server")
      config.prepare(:worker) do |w|
        socket = w.path("redis.sock")
        w.spawn(server, "--port", "0", "--unixsocket", socket)
        w.wait_until { File.socket?(socket) }
        {"REDIS_URL" => "unix://#{socket}"}
      end
      connection = config.in_worker { |w| Connection.new.tap { |redis| w.at_stop { redis.close } } }
      config.metric("redis_commands") { connection.value.commands }.costly
      connection
    end
  end
end
```

Duel calls `configure` once for each configuration, the first time
that the plugin is used. A plugin that needs another, such as a plugin
for an app that needs a database's, calls `config.use` itself, with the
options it needs. If the project used that plugin first, with options
of its own, the project's use stands. A later use can repeat the
options of the first, but another option raises `Duel::Error`, so pass
only the options that you need. A plugin can also add its own kind of
benchmark to the DSL. For more information, see
[Add to the DSL](#add-to-the-dsl).

Duel puts the require paths of every gem named `duel` or `duel-*` that
the runner loaded on each worker's load path, ahead of the version's own
bundle. A worker that runs a version's own bundle (with
`BUNDLE_GEMFILE` set to the version's `Gemfile`, say) can still require
your plugin, even if that bundle doesn't have it, and both versions are
measured with the runner's copy. Duel doesn't do the same for your
plugin's dependencies, such as the library that it measures: those come
from the version's bundle.

When you write a plugin, follow these guidelines:

- Name its measures after the plugin, such as `redis_*`, so that two
  plugins' measures never clash.
- Give benchmarks helpers as module functions, such as
  `Duel::Redis.url`.
- Inside `module Duel`, write `::Redis` for the library's own constants,
  because `Redis` is the plugin's there.
- Make what a worker needs for itself with `c.in_worker`, and return
  what it returns from `configure`. Don't keep it in the module.
- Set up what a whole version needs once, such as its bundle, with
  `c.prepare(:version)`, not in each worker's `c.prepare(:worker)`. Run
  its commands on the version's Ruby: `v.env` puts it first on `PATH`.
- If each worker's `c.prepare(:worker)` starts something that takes a
  lot of memory once it's used, such as a database server, say how much
  at most, in bytes, as the module's `worker_memory`, for example
  `def self.worker_memory = 450 << 20`. Duel fits its workers in the
  memory available by what one of each version takes as it starts, and
  a server takes more as it's used, so Duel counts at least this much
  for each worker. A version of Duel before 0.1.8 ignores it.
- If what each worker's `c.prepare(:worker)` starts takes something the
  machine has only so much of, such as a System V shared memory segment
  for a postgres (macOS allows 32 in all), say how many workers' it has
  room for at once, counting each version's, as the module's
  `worker_limit`, or `nil` for no limit, for example
  `def self.worker_limit = 24`. Duel runs no more workers than that at
  once, running fewer benchmarks at a time and then fewer workers of
  each version, and fails, saying so, where `--jobs` and `--processes`
  (or `c.processes`) given would run more. A version of Duel before
  0.3.1 ignores it.
- If a worker's server listens on a Unix socket in `w.dir`, give the
  plugin an option to listen on a port instead, and default it to
  where `Duel.unix_sockets?` is false, for example
  `def self.configure(config, tcp: !Duel.unix_sockets?)`. It's false on
  Windows, where a server's own build often has Unix sockets that Ruby
  can't reach, and where Ruby has no Unix sockets at all (JRuby on
  Windows). Start the server, and wait until it's ready, inside
  `w.on_free_port { |port| ... }`, so that a server whose port another
  process took first is started again on another. Check that the server
  that answers is the worker's own: what took the port may be another
  worker's server, which answers just the same. Wait for something that
  only a server that has its port does, such as making its pid file
  (memcached and MySQL), or compare its pid with the one in its pid file
  (Redis). Don't stop a server by its port unless it's the worker's own.
  A version of Duel before 0.3.2 has `w.free_port` alone.
- If the plugin does something differently on Windows, ask
  `Duel.windows?`, for example
  `def self.configure(config, pg_ctl: Duel.windows?)`, not
  `Duel::Platform` or `RbConfig` yourself: Duel's internals can change
  in any release, and `Duel.windows?` won't. A version of Duel before
  0.2.0 doesn't have it.
- If the plugin starts a server program, find it with
  `Duel.find_program(server)`, which takes a path (anything with a `/`
  or a `\` in it, expanded) as it is, and looks for a name on the
  `PATH`, adding `.exe` on Windows. It returns `nil` if there's none,
  and `Duel.path?(server)` tells the plugin's error whether to say it
  isn't on the `PATH`, for example
  `Duel.find_program(server) || w.fail!("no #{server}#{" on the PATH" unless Duel.path?(server)}")`.
  A version of Duel before 0.3.0 doesn't have them.
- Give a plugin that starts a server the options that Duel's own server
  plugins share, by the same names:
  - `server:`, its program (by default `DUEL_<NAME>_SERVER`, or the
    program's name), found with `Duel.find_program`.
  - `settings:`, a Hash of more of the server's settings, by the
    server's own names, passed after the plugin's own so that they win.
  - `env:`, the variables given its address besides the plugin's own
    `DUEL_<NAME>_*` one.
  - `tcp:` (see above).
- To read a project's settings outside a run, as a generator that writes
  its files might, load its `.duel.rb` with `Duel.load_config(path)`,
  which returns its configuration. Before 0.2.0, it was private.

> [!IMPORTANT]
> A helper that's meant for setup, such as one that runs a query, must
> call `Duel.unmeasured!` first, for example
> `Duel.unmeasured!("Duel::Redis.reset")`. It raises an error during a
> timed stretch (when `Duel.measuring?` is true), where what the helper
> does would be counted. That includes the block of
> `Duel::Testing.measure`, but not the block's `untimed` blocks.

Duel raises `Duel::Error` when something is used wrong, such as a
setting that doesn't exist, or a helper that's called where it would be
counted. A prepare block that fails (`w.failed`, `w.run`, or `w.wait_until`),
or a worker that dies or hangs, raises `Duel::Failed`, a subclass of
`Duel::Error`. A plugin's prepare block can raise it too.

## Add to the DSL

To give benchmarks a kind of benchmark of the plugin's own, such as a
request to an app, define a module named `DSL` inside the plugin's
module. Its public methods are DSL methods: once `.duel.rb` uses the
plugin, files of benchmarks can call them. Duel loads the files of
benchmarks after `.duel.rb`, so the plugin's registration with
`Duel.plugin` is all that a plugin needs. Duel calls a DSL method on the
object that files of benchmarks run on, so it can call `duel`:

```ruby
# lib/duel/my_app.rb
module Duel
  module MyApp
    Duel.plugin(:my_app, self)

    def self.configure(config)
      # ...
    end

    module DSL
      def duel_request(name, path, **options, &prepare)
        duel(name, around_iteration: ::MyApp::ROLLBACK, **options) do
          env = ::MyApp.env_for(path)
          instance_exec(env, &prepare) if prepare # in the benchmark's context
          ::MyApp.call(env)
        end
      end
    end
  end
end

# .duel.rb
Duel.configure { |c| c.use :my_app }

# duel/requests_duel.rb
duel_request "posts: index", "/posts"
```

Inside the plugin's module, `DSL` is the plugin's own module, so write
`Duel::DSL` for Duel's.

A benchmark that the method defines, with `duel` or `duel_process`,
belongs to the file of benchmarks that called the method, not to the
plugin's file. It gets that file's hooks, the same as a benchmark that
the file defines with `duel`. That holds even if the block that the
method gives `duel` is the plugin's, as in the previous example, or if
the method calls another DSL method. A hook that the method adds, such
as `before_sample { ... }`, is the calling file's too.

Pass the benchmark's own hooks on to `duel`, as options, such as
`setup:`, so that your method takes them the same way that `duel` does.

If a method's name is taken, `c.use` raises `Duel::Error` and names
what took it. A name is taken if the DSL already has a method of that
name, Duel's own or another plugin's, or if every object has one, such
as Kernel's `test`, which the DSL method would hide. So name the method
after the plugin, such as `duel_request` for a plugin for apps. A DSL
method is also a name that a project's helpers can't have. For more
information, see
[Share code between benchmarks](benchmarks.md#share-code-between-benchmarks).

Reopening `Duel::DSL` instead isn't supported: a method that you define
that way can silently replace Duel's or another plugin's.

## Add a command

A gem can add a command to `duel`, such as `duel hello`. For `duel
NAME`, Duel requires `duel/command/NAME` from the load path, as `c.use`
requires a plugin, so the gem's file is `lib/duel/command/hello.rb`. It
registers the command with `Duel.command`, under the name that you
type. Duel makes the command with the arguments after its name, the
environment, and where to print, and returns what `run` returns as
the exit status:

```ruby
# lib/duel/command/hello.rb
require "duel"

module Duel
  module Command
    class Hello
      Duel.command("hello", self)

      def initialize(argv, env:, out:, err:)
        @argv = argv
        @out = out
      end

      def run
        @out.puts "hello, #{@argv.first}"
        0
      end
    end
  end
end
```

A command's name is lowercase letters, digits and hyphens, starting
with a letter. Name it after the gem, as you would a DSL method, so it
doesn't take another gem's. Duel's own commands that aren't registered
this way (`init`, `comment`, `mark-passed`, `badge`, `clean` and
`base`) are never looked up, so a command can't replace one. Where no
file is there to require, `duel NAME` fails as an argument that `duel`
doesn't take. A file that's there but registers no command `NAME`
fails, saying so.

A command that runs as `duel` does, with its options, `.duel.rb`, the
project's lock and its reports, as duel-rank's `duel rank` does,
subclasses `Duel::CLI`. Its `run` calls `execute`, which parses the
options, loads `.duel.rb`, and calls `perform(config, settings)`
holding the project's lock, which returns the exit status. It
overrides what it does its own way:

- `usage`: what `--help` says first.
- `settle(settings)`: the settings, parsed, as the command takes them.
  Raise `OptionParser::InvalidOption` for an option it doesn't take.
- `left_out_variables`: the `DUEL_*` variables it leaves out,
  unchecked, which a job that runs `duel` too may set.
- `perform(config, settings)`: what it does. `out` is where it prints,
  `publish(markdown, json)` writes its reports (see below), and
  `Duel::Baseline.build(config, dir, "the tree")` builds a tree as
  `duel` builds the candidate.
- `verb`: what it does, as the report of a run that couldn't says it
  (`"compare"`).
- `note(status, exit, message, settings)`: the JSON report of a run
  that didn't `perform`.
- `outputs(status)`: the step outputs it sets. A command that comments
  on nothing sets none, so it leaves a `duel` run's in the same job
  alone.

```ruby
# lib/duel/command/check.rb
module Duel
  module Command
    class Check < Duel::CLI
      Duel.command("check", self)

      def run = execute

      private

      def usage = "Usage: duel check [options]\n\n"

      def perform(config, settings)
        out.puts "checking #{config.root}"
        0
      end

      def verb = "check"

      def outputs(_status)
      end
    end
  end
end
```

A command's reports can read as Duel's do with `Duel::Report`, which
`duel` and duel-rank's `duel rank` build theirs on. In Markdown, `Report.code(text)`
sets text as code, `Report.escape(text)` keeps Markdown from reading
anything into it, `Report.cell(text)` keeps it in its table cell (on one
line, its pipes escaped, before `code`), `Report.block(text)` fences it,
and `Report.note(mark, title, reason)` is the report of a run that
didn't get as far as a verdict. A heading starts with one of the marks:
`PASSED_MARK`, `IMPROVED_MARK`, `FAILED_MARK`, `ACCEPTED_MARK` or
`NEUTRAL_MARK`. As JSON, `Report.head(status, exit, settings, kind:)`
is what every report starts with (see [JSON reports](json.md)), so a
program can read a command's report as it reads Duel's. Its `settings`
are a run's `Duel::Settings`: a command that takes none of `duel`'s
options gives `Duel::Settings.defaults`. `kind` names
your command's kind of run. Duel reads no report's `kind`, so there's
nothing to register it with, but name it after your gem, as you would
a command. `Report.publish` writes each report where it's asked for,
and adds the Markdown to GitHub Actions' job summary. It takes each as
a block, and makes only those it writes:

```ruby
markdown = -> { "### #{Duel::Report::PASSED_MARK} Duel: #{Duel::Report.code("hello")} said hello\n" }
json = -> { Duel::Report.head("passed", 0, Duel::Settings.defaults, kind: "hello").merge("said" => "hello") }
Duel::Report.publish(markdown, json, markdown_path: @markdown, json_path: @json, env: @env)
```

## Add a kind of run

`duel` and duel-rank's `duel rank` are two kinds of run, each with
files of its own: `duel` loads the files of benchmarks, and `duel rank`
the files of ranks, and neither loads the other's. A kind of run is
named by its mode, a Symbol: `:duel` is Duel's. A plugin declares its
own in `configure`, with the files its workers load by default, which
`.duel.rb` can change with `c.files`, before or after `c.use`:

```ruby
def self.configure(config)
  config.mode(:check, files: "duel/**/*_check.rb")
end

# .duel.rb
Duel.configure do |c|
  c.use :check
  c.files(:check, "perf/*_check.rb")
end
```

`duel` loads the files of benchmarks but for any file that another kind
of run's files take, so a glob as broad as `duel/**/*.rb` leaves each
kind of run its own. A file that two other kinds of run both match
fails, saying so, and so does one that a glob of benchmarks matches
where that glob isn't the broader: where it has no wildcard, or leaves
out some of the other kind of run's files in its own directory. Duel
can't tell such a glob from one of the other kind of run's that would
take every benchmark from `duel` without a word. Where the glob of
benchmarks is the broader, a file it leaves to your kind of run that
defines a benchmark of `duel`'s fails, saying so: one that calls
`duel_process`, or `duel` with no `mode:` (or `mode: :duel`). A `duel`
with your `mode:`, as your DSL method calls it, is your kind's.

Each worker knows its kind of run, `Duel.mode`, and its side,
`Duel.side`: `"head"` for the candidate, and `"base"` for the
baseline. Outside a worker, as in a plugin's tests, the mode is
`:duel` and the side is `nil`. A kind of run that measures one tree
uses the side to run something else on each: duel-rank's `duel rank`
runs each pair's earlier entry on the head's side and its later entry
on the base's. A DSL method for a kind of run calls `Duel::DSL.only_in`
first, so that a definition in another kind's files fails, saying
where it goes:

```ruby
module DSL
  def duel_check(name, &body)
    Duel::DSL.only_in(:check, "duel_check", name)
    # ...
  end
end
```

A DSL method defines a benchmark of its kind of run with `duel`'s
`mode:`, and gives it `meta:`, what its kind of run needs to know of
it, under your plugin's own key. The runner learns it as the
benchmark's `"meta"`. What a method learns as it loads, beside its
benchmarks, such as what it left out and why, it records with
`Duel.record`, under the same key, and the runner learns that too. A
worker sends both to the runner, so give them only strings, numbers,
`true`, `false`, `nil`, and arrays and hashes of them:

```ruby
module DSL
  def duel_check(name, limit:, skip: nil, &body)
    Duel::DSL.only_in(:check, "duel_check", name)
    return Duel.record("checks")[name] = {"skipped" => skip} if skip

    duel(name, mode: :check, meta: {"check" => {"limit" => limit}}, &body)
  end
end
```

duel-rank's `duel_rank` works this way: each of its pairs has the rank
it's a pair of in its `meta`, under `"rank"`, and it records each rank,
with what its `skip:` left out, under `"ranks"`.

`duel` takes three more options for a kind of run's benchmarks.
`entry:` is what this side runs, which the block is given first, as
each of duel-rank's pairs is given the entry its side runs. `cases:`, a
Hash of inputs by name (or a list of them), runs every case in each
sample, the block given the case's input (after the entry, where it has
one), and judges the benchmark by the geometric mean of its cases'
timings, so that each case counts as much as another. A sample of cases
is sized so that its quickest case alone takes long enough to measure.
Each of its timed metrics has its quickest case's too, as `"least"`,
its slowest's, as `"longest"`, and every case's together, as
`"total"`. And `cpu:` says whose CPU time it takes: the benchmark
thread's (`:thread`) or the whole process's (`:process`):

```ruby
duel(pair, mode: :rank, judge: :timed, entry: backend, cases: {"small" => small, "big" => big}, cpu: :thread) do |backend, input|
  MyLib.parse(input, backend: backend)
end
```

`Duel::Definition.case_names(cases)` names cases as Duel does (a
Hash's keys, as strings, or a list's places, from `"1"`), for a DSL
method that gives them in its `meta` or its errors. A DSL method that
defines more than one benchmark checks each name with
`Duel.benchmark?(name)` before it defines any, so that a name that's
taken leaves none of them defined, as `duel_rank` does with its pairs.

Once both versions have measured a benchmark, a `Duel::Judging` judges
it. `duel`'s, `Duel::Judging::DUEL`, judges every timed metric that
both versions measured, and skips a benchmark that the baseline can't
set up, as new. A kind of run that judges in its own way subclasses
it. `metrics(benchmark, measured)` gets the benchmark (its `"name"`,
`"meta"` and the rest, as a worker describes it) and the specs of the
timed metrics measured on both versions, and returns those to judge
it on. Each is judged against its `"limit"`, which you can change.
`new_on_baseline?(benchmark)` says whether a benchmark that the
candidate set up and the baseline couldn't is new (skipped), or
broken (an error):

```ruby
class Check < Duel::Judging
  # On CPU time alone, against the limit that its definition gave.
  def metrics(benchmark, measured)
    limit = benchmark.fetch("meta").fetch("check").fetch("limit")
    measured.select { |spec| spec.fetch("name") == "cpu" }.map { |spec| spec.merge("limit" => limit) }
  end

  # One tree runs on both sides, so one the baseline can't set up is broken.
  def new_on_baseline?(_benchmark) = false
end
```

A `Duel::Measuring` says how a benchmark is measured before it's
judged. `sample_ns(benchmark)` is the CPU time that each sample aims
for, in nanoseconds. `most_pairs(benchmark, by_process:)` is the most
pairs of samples to take, judged over pairs or, with workers enough,
by process. `settle?(benchmark)` says whether to stop once every
timed metric is decided, or to take the most pairs whatever they say.
`duel`'s, `Duel::Measuring::DUEL`, aims at 1 ms (10 ms for a benchmark
judged on its timings alone), takes up to 60 pairs (120 by process),
and stops once it's sure. How Duel warms up, finds the floors, and
works out intervals and verdicts stays Duel's:

```ruby
class Fixed < Duel::Measuring
  # Always 30 pairs: a run as long whatever it finds.
  def most_pairs(_benchmark, by_process:) = 30
  def settle?(_benchmark) = false
end
```

A benchmark can keep what it learns of each sample for its kind of
run, under the plugin's own key, with `sample_meta` in its block or
its hooks. It returns what it's given, and keeps it only in a measured
sample, not in the benchmark's trial run, nor in a sample of its peak
memory or a profile. A metric can keep its own in the sample's `meta`
Hash, from `start_sample` or `stop_sample`. Where a sample keeps the
same key more than once (in its runs, or a pair's cases), the last
one stays. A worker sends it to the runner, so keep only strings,
numbers, `true`, `false`, `nil`, and arrays and hashes of them. The
benchmark's `Result#meta` has what the samples of the pairs it was
judged on kept, each version's in the order they were taken:

```ruby
duel("parse", mode: :check) do
  sample_meta("check", {"nodes" => Parser.parse(source).size})
end

result.meta # => {"check" => {"baseline" => [{"nodes" => 412}, ...], "candidate" => [...]}}
```

A kind of run's runner is a `Duel::Runner` of its own, as duel-rank's
`duel rank`'s is (`Duel::Rank::Ranking`). Make one with `new(config, settings,
base_root, out:)`. `run` measures every benchmark of its kind and
returns their Results, and `passed?(results)` says whether they
passed. It overrides what it does its own way, and Duel's are the
default:

- `mode`: the kind of run (see `config.mode`), whose files its workers
  load. Duel's is `:duel`.
- `sides`: what each side measures, a `Duel::Side` of each tree by
  name, `"baseline"` and `"candidate"`. A side can name its own Ruby,
  as `c.ruby` does, over the run's, and add to its environment:
  `Duel::Side.new("baseline", root, "/opt/rubies/3.4/bin/ruby",
  {"MY_FLAG" => "1"})`. Duel's are the baseline's tree (`base_root`)
  and the candidate's. `duel rank` gives one tree to both, as
`base_root` and `--candidate`'s.
- `judging`: its `Duel::Judging`. `duel rank` gives
  `Duel::Rank::Ranking::Judging`.
- `measuring`: its `Duel::Measuring`.
- `announce(names)`: what it says as it starts, of the benchmarks it
  measures, by name. `duel`'s says what it compares.
- `conclude(results, names)`: what it does with the results once it
  has confirmed what looked worse, before it reports. `duel`'s judges
  them across the board, profiles what regressed, and measures again
  what looked faster.
- `report(results, seconds)`, `line(result)` and `explanation(result)`:
  its report, a measurement's line, and what it says of a regression.
- `kind` (`"benchmark"`), `suspected(count)` and `more_times`: its
  words, for what it measures and what it measures again.

It builds them on `config`, `settings` (a `Duel::Settings`) and `out`,
and once it starts measuring, `benchmarks` (what the workers said of
each, by name, with its `"meta"`) and `records` (what DSL methods
recorded, by key: see `Duel.record`). `width` is the width of a line's
name, `interval_over` says what an interval is over, `amount(value, n,
measured)` says an amount an iteration, `cut_short` and
`cut_short_note` say what a run cut short at its time limit left
undone, and `Duel::Runner.count(number, noun)` counts. The rest of
`Duel::Runner` isn't yet an interface for a gem to build on.

## Run code around every benchmark

A plugin can give hooks for every benchmark that runs in a worker,
with the same names that `.duel.rb` uses. For what each hook does, and
the order of hooks at several levels, see
[Run code around a benchmark](benchmarks.md#run-code-around-a-benchmark).
A plugin's hooks are the configuration's, so they run before a file's
and a benchmark's own, in the order that they were given, and they run
where they're written, with the plugin's module as `self`:

- `c.before_sample { ... }` runs before every sample, warm-up samples
  included, and isn't measured. Use it to put back what earlier samples
  changed, such as reloading a database's fixtures, so that every
  sample starts alike.
- `c.after_iterations { ... }` runs after each sample's iterations, and
  is the one hook that Duel measures, with them. Use it to do the work
  that the iterations started and left to be done later, such as jobs
  that they enqueued, so that the work counts as the benchmark's. For a
  benchmark with an `around_iteration` hook, Duel runs it after each
  iteration, inside the iteration, before the hook undoes anything.
- `c.around_iteration { |iteration| ... }` runs around each iteration of
  every benchmark, and calls `iteration.call` once. Only the iteration
  is measured. A benchmark whose block takes the number of iterations
  can't run inside one, so a plugin that gives one for every benchmark
  rules those out. To apply one to some benchmarks, such as rolling back
  each request, make it a lambda that a project can give to a file or
  to one benchmark (`around_iteration: MyApp::ROLLBACK`), or pass it to
  `duel` from the plugin's DSL method.

```ruby
def self.configure(config)
  config.before_sample { MyJobs.clear }
  config.after_iterations { MyJobs.run_pending }
end
```

A process benchmark (`duel_process`) runs no hooks.

## Set up and tear down a metric in each worker

A metric often needs something of its own in each worker, such as a
subscription to notifications. Running totals and a metric class use
the same names for it:

- For running totals, call `open` and `close` with blocks on what
  `c.metric` returns. Duel runs the `open` block when the worker opens
  the metric, before the metric's first reading, and the `close` block
  when the worker ends. `open`, `close`, `details`, and `costly` each
  return the metric, so you can chain them.
- For a subclass of `Duel::Metric`, define `open` and `close` methods.
  Duel makes and opens each metric once in each worker, after the
  `c.in_worker` blocks, and calls `close` when the worker ends. Its
  per-sample methods are `start_sample`, `stop_sample`,
  `pause_sample`, and `resume_sample`.

```ruby
def self.configure(config)
  counter = Counter.new
  config.metric(MEASURES) { counter.totals }
    .open { counter.subscribe }
    .close { counter.unsubscribe }
    .details { |stretches, sample| counter.details(stretches, sample.n) }
  counter
end
```

Duel closes a worker's metrics last first, and then runs what its
`c.in_worker` blocks gave `at_stop`. A metric whose measures are all
left out (`c.measure(name, skip: true)`) isn't made, so it's neither
opened nor closed. To set up nothing for one measure that's left out,
`open` can call `c.skip?(name)`.

## Explain a sample

A metric can say what it saw in a sample, so that a regression comes
with its cause, such as the statements that a benchmark sent most. Duel
shows what the metric said under each regression, for each version.

For running totals, call `details` with a block on what `c.metric`
returns. The block receives the following:

- `stretches`: an Array of the sample's measured stretches. Each
  stretch is a pair of readings, `[started, stopped]`, taken when Duel
  started measuring and when it stopped. A sample has one stretch, and
  one more for each `untimed` block in it. A sample of a benchmark with
  an `around_iteration` hook has one stretch for each iteration, and two
  more, before the first iteration and after the last, which measure
  next to nothing.
  For a costly metric (see
  [Account for the cost of reading](configuration.md#account-for-the-cost-of-reading)),
  it has one stretch, and one more for each `untimed` block, as any
  other sample does.
- `sample`: the sample. `sample.n` is its number of iterations, and
  `sample.benchmark` is the benchmark, with its `name`, and what it's
  judged on: `judge` (`[:timed, :counted]`, say), and `timed?`,
  `counted?` and `peak_memory?`.

A reading has the following:

- `totals`: the totals that the metric's block read, by name. A total
  that the block couldn't read is `nil`.
- `total(name)`: one total. It raises `Duel::Error` for a total that
  couldn't be read, or one that the metric doesn't measure.
- `context`: what else the block read with the totals, if it returned
  `[totals, context]`, or `nil`.

What a sample measured is the sum, over its stretches, of what each
total grew by, less what reading the totals costs. For a subclass of
`Duel::Metric`, `details` is a method, which explains the sample that
the metric last stopped, from what its `start_sample` and `stop_sample`
kept.

The block, or method, returns one of the following:

- A String, which explains each of the metric's measures.
- A Hash of Strings by measure name, which explains only those measures.
- `nil`, which explains nothing.

Duel calls it in the worker, right after each sample stops, outside what
it measures. That's after every sample, including warm-up samples and
those that a worker takes to calibrate an `around_iteration` hook, not
only after a regression. Duel doesn't call it after a stretch that
`untimed` paused.
So keep it cheap: return `nil` unless something looks worse, for
example `return if within?(more, sample.n)`. For a count, Duel shows
what the metric said of the sample that the count came from. For a
timing, it shows what the metric said of the latest sample.

## Test a plugin

`require "duel/testing"` provides what a plugin's tests need:

```ruby
config = Duel::Config.new
config.use :redis
Duel::Testing.prepare(config) do |env| # prepared as a worker is, env set
  Duel::Testing.measure(config) { Redis.new.set("k", "v") } # => {"redis_commands" => 1, ...}, with #details
end

base = Duel::Testing.project(dir, "lib/my_cache.rb" => "...", "duel/cache_duel.rb" => "...", ".duel.rb" => "...")
Duel::Testing.compare(base, candidate).passed? # whole comparisons, in workers
```

`Duel::Testing` has the following methods:

- `prepare(config)`: runs the configuration's `c.prepare(:version)`
  blocks, named for the version (`"head"`), and then its
  `c.prepare(:worker)` blocks, as Duel prepares a worker. It sets the
  environment that they return while its block runs, and stops what
  they started after. `name:` names the worker (`"head-1"` by
  default), and `root:` is the version's tree (the configuration's root
  by default). `cache:` is where `w.cached` builds go. By default,
  that's one directory for the whole test process. To look inside it,
  give your own.
- `measure(config)`: measures a sample of its block in a worker of its
  own, which runs its `c.in_worker` blocks and makes its metrics the
  way that a worker does, and which ends after the sample. It runs the
  configuration's hooks as a worker runs a benchmark's. Its block
  receives the benchmark's context, with `untimed`, as a benchmark's
  does: `measure(config) { |s| s.untimed { ... } }`. The block is one
  iteration, and `measure` runs it `n:` times (once by default), as a
  worker runs a benchmark's block that takes no `n`. With an
  `around_iteration` hook, the configuration's or its own, each
  iteration runs inside the hook, the way that a worker runs a
  benchmark with one, including what it learns first to subtract the
  hook's work from a costly metric. `judge:` makes the sample a
  benchmark's that has, for example, `judge: :timed`. It also takes the
  benchmark's own hooks, as `duel` does, such as `before_sample:`. It
  returns a Hash of what was measured, by name, whose `details` are
  what the metrics said of the sample, by measure.
- `in_worker(config) { ... }`: runs the block as a worker, and ends it
  the way that a worker ends, so what its `c.in_worker` blocks gave
  `at_stop` runs after the block. Every `measure` in the block is that
  worker's, and so is the `value` of what `c.in_worker` returned.
  Inside the block, `Duel::Testing.metrics(config)` returns the
  worker's metric instances. Check what a worker holds, such as a
  subscription or an open connection, inside the block: after a
  `measure` of its own, a worker has ended.
- `taking_ports(*calls) { |given| ... }`: runs its block with the
  ports that `w.free_port` gives at the numbered calls (0 is the first)
  already taken, each by a server that hangs up on whatever connects,
  to test that a plugin starts its server again on another port (see
  `w.on_free_port`). Its block gets the ports given so far:
  `taking_ports(0) { |given| prepare(config) { ... } }` takes the
  first, and the server should end up on `given.last`.
- `project(dir, files)`: writes a small project of the given files.
- `compare(base, candidate)`: compares two projects in workers. See the
  following paragraphs.
- `sample(n: 1)`: a stand-in sample of `n` iterations, which measures
  nothing, for a metric's `start_sample` or a `details` block. `name:`
  and `judge:` describe its benchmark.
- `reading(totals, context)`: a stand-in reading of running totals, by
  name, with the context that was read with them. A sample's stretches
  are pairs of readings.
- `details(metric, stretches, sample)`: what the `details` block of
  running totals says of the stretches of a sample. `metric` is what
  `c.metric` returned, and `sample` is `sample` by default.

`measure` runs the configuration's `before_sample` hooks before the
sample, and its `after_iterations` hooks after its block, measured with
it, the same way that a worker does. With an `around_iteration` hook,
it runs the `after_iterations` hooks after each iteration. The
benchmark's own hooks run in its context, the same as a benchmark's
own hooks do, while the block keeps its own `self`.

A plugin whose metrics read a server says that they're costly, so that
a benchmark with an `around_iteration` hook doesn't make a round trip to
the server for each iteration. To check that what such a hook sends the
server isn't counted, measure with one:

```ruby
rolled_back = lambda do |iteration|
  pg.exec("BEGIN")
  iteration.call
  pg.exec("ROLLBACK")
end
Duel::Testing.measure(config, n: 20, around_iteration: rolled_back) { pg.exec("INSERT INTO items VALUES (1)") }
# => {"postgresql_queries" => 20, "postgresql_rows" => 20, ...}
```

To test or benchmark what a metric says of a sample, without a worker,
use the stand-ins:

```ruby
metric = config.metrics.first # what c.metric returned
stretches = [[Duel::Testing.reading({"rows" => 1}, views_before), Duel::Testing.reading({"rows" => 4}, views_after)]]
Duel::Testing.details(metric, stretches, Duel::Testing.sample(n: 3)) # => {"rows" => "an iteration: 1× ..."}
```

A plugin's tests find what the plugin added in `config.metrics`, the
metrics in order. Each metric has its `measures` and their `settings`,
with every setting filled in. For example,
`config.metrics.first.settings.fetch("redis_cpu")` is
`{kind: :timed, unit: "µs", floor: 300, ...}`.

`compare` takes `duel`'s options as keywords: `processes:` (two unless
given, too few for an interval over workers, so each timing is judged
over its pairs: enough to test a plugin, but not to judge how calibrated
its intervals are), `timeout:`, `limit:`, `warm:`, and `filter:` (a Regexp). It
returns the comparison: `passed?`, its `output` (what `duel` would have
printed), and its `results`, one for each benchmark.
`comparison["name"]` finds one. A result has the following:

- Its `name`, `passed?`, and the measures that it `regressed` on. When
  no one timing was slower in every measurement, but each measurement
  had one that was, those are the timings that were slower in any.
- Each `timed` measure's `"verdict"`, `"median"` ratio, and
  `"interval"` (over its `"pairs"` of samples), the `"limit"` that it
  was judged by, whether it's judged `"across"` the board, and each
  version's median (`"baseline"` and `"candidate"`), by name.
- Each `counted` measure's fewest on each version (`"baseline"` and
  `"candidate"`) over a sample's `"n"` iterations, with its
  `"per_iteration"` and `"per_sample"` (both with their `"unit"` and
  `"plural"`), by name.
- What metrics said of it (`details`), by measure and by version.
- Its peak `memory`, by version, when it was asked for.
- Its iterations a sample (`n`), and its `seconds`.
- Why it was `skipped` (the baseline couldn't run it), or its `error`.
- Its `confirmations`: the measurements that confirmed it was worse.

To test a kind of run of your own (see
[Add a kind of run](#add-a-kind-of-run)), or a command, without
starting a worker, fake the workers. `with_fake_workers` yields
`Duel::Testing::FakeWorkers`, and every worker that Duel starts during
the block is one of its fakes, in your test's process. A fake worker
answers a sample with measures that its block works out from the
version (`"baseline"` or `"candidate"`), the iterations and the
worker's label, so every ratio is exact:

```ruby
Duel::Testing.with_fake_workers do |workers|
  workers.benchmark("parse", meta: {"check" => {"limit" => 1.1}}) do |side, n, _label|
    {"timed" => {"cpu" => n * (side == "candidate" ? 110_000 : 100_000)}, "counted" => {}, "heap" => 0}
  end
  workers.records = {"checks" => {"slow" => {"skipped" => "no"}}}
  # ... run your kind of run, then check what it asked of the workers:
  workers.requests("sample") # => [["base-1", "parse", {n: ..., runs: ..., count: ...}], ...]
end
```

A benchmark without a block takes `per_iteration` CPU time (100 µs
unless set for a version), two allocations and 1 KB an iteration.
`workers.fail(label, op, name)` makes a worker's request raise, and
`fail(label, "new")` makes starting it raise. `metrics`, `memory`,
`profiler`, `jit`, `records`, `rubies`, `extensions` and `gem_dirs` are
what every worker, or each version's, says it has. `log` is every
request, and `made` is each worker's arguments when it was started.
