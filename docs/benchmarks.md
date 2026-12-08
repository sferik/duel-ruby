# Write benchmarks

This page covers what a benchmark can do beyond timing a block: run
code around its samples and iterations, share code with other
benchmarks, give both versions the same work, choose what it's judged
on, and benchmark a whole process. For a first benchmark, with `once`,
`untimed`, and a block that takes the number of iterations, see
[Write a benchmark](../README.md#write-a-benchmark).

## Run code around a benchmark

A *hook* runs code around a benchmark's samples or iterations, such as
setting up a client once, or emptying a queue before every sample. Duel
has the following hooks:

| Hook | When it runs, in each worker | Measured |
|---|---|---|
| `setup` | Once, before the benchmark's samples | No |
| `teardown` | Once, after the benchmark's samples | No |
| `before_sample` | Before every sample, warm-up samples included | No |
| `around_iteration` | Around each iteration, which it's given to run | Only the iteration |
| `after_iterations` | After each sample's iterations, or after each iteration with `around_iteration` | Yes |

You can give a hook at three levels, with the same name at each:

- In `.duel.rb`, for every benchmark: `c.before_sample { ... }`.
- At the top of a file of benchmarks, for every benchmark in the file:
  `before_sample { ... }`.
- As an option of one benchmark, with a lambda:
  `duel "name", before_sample: -> { ... } do ... end`.

```ruby
# duel/client_duel.rb
setup { @client = MyClient.new(timeout: 1) }
teardown { @client.close }

duel("client: one request") { @client.get("/") }
duel("client: ten requests", setup: -> { @client.warm }) { 10.times { @client.get("/") } }
```

When several levels give the same hook, Duel runs `.duel.rb`'s first,
then the file's, then the benchmark's own, each in the order that it was
given. `teardown` runs in the reverse order, so what's set up last is
torn down first. `around_iteration` hooks nest, outermost first: the
hook from `.duel.rb` runs around the file's, which runs around the
benchmark's.

A file's hooks and a benchmark's own run in the benchmark's context, so
they share its instance variables. Hooks in `.duel.rb` run where they're
written, which suits a plugin's hooks. Only `around_iteration` takes
a parameter, its iteration: a hook of any other kind that takes one
fails, before anything runs.

Inside a benchmark's own block, `once { ... }` runs its block the first
time that the benchmark runs, and isn't timed, as in
[Write a benchmark](../README.md#write-a-benchmark). It's for what one
benchmark needs, in its own block, where the `setup` hook is for what
it needs before its block runs, or for what every benchmark in a file
needs.

A process benchmark (`duel_process`) doesn't run in a worker, so it
runs no hooks. See [Benchmark a whole process](#benchmark-a-whole-process).

## Start every sample alike

A worker measures each benchmark over many samples. If a benchmark
changes something that later samples see, such as rows that it inserts
or items that it pushes onto a queue, later samples measure different
work. A `before_sample` hook puts back what earlier samples changed, so
that every sample starts alike. Duel doesn't measure it:

```ruby
# duel/queue_duel.rb
setup { @queue = MyQueue.new }
before_sample { @queue.clear } # not measured

duel("queue: push") { @queue.push(1) }
```

To start every sample of every benchmark alike, for example by emptying
a database's tables, give the hook in `.duel.rb`:

```ruby
Duel.configure do |c|
  c.before_sample { MyDatabase.truncate_all } # not measured
end
```

## Undo each iteration

Some work changes what the next iteration sees, such as a request that
creates a record. To undo each iteration without measuring the undo,
use an `around_iteration` hook. Duel runs the hook around each
iteration, and the hook calls `iteration.call` exactly once. Duel
measures only the iteration: nothing else that the hook does is timed
or counted.

```ruby
rolled_back = lambda do |iteration|
  Post.transaction do
    iteration.call
    raise ActiveRecord::Rollback
  end
end

duel "posts: create", around_iteration: rolled_back do
  Post.create!(title: "Hello")
end
```

`iteration.call` returns what the iteration returns. A benchmark that
runs inside an `around_iteration` hook, from any level, can't take a
block parameter, because the hook runs once for each iteration.

To leave out what the hook does, Duel pauses every metric after each
iteration and resumes it before the next one. That reads each metric
twice per iteration, and part of that reading lands inside the
iteration. Duel learns how much in each worker, before it measures the
benchmark, and subtracts it from every iteration. Pausing allocates
nothing, so counts stay exact.

A metric that's costly to read, such as one that queries a database
server's statistics, would take a round trip to the server twice per
iteration. So Duel doesn't pause a metric that says it's costly (see
[Account for the cost of reading](configuration.md#account-for-the-cost-of-reading)).
It reads that metric only when a sample starts and stops, and subtracts
what the hook adds to it instead. Duel learns that in each worker,
before it measures the benchmark, from a few samples of their own, in
which it pauses the metric around each iteration. The hook's own work,
such as a transaction's `BEGIN` and `ROLLBACK`, isn't counted, and
neither is work of the hook's that depends on the iteration, such as
deleting what the iteration wrote. The plugins for servers, such as
[PostgreSQL](https://github.com/sferik/duel-ruby/tree/main/plugins/postgresql),
say that their metrics are costly.

The pausing still adds a little to each iteration, the same on both
versions, and it takes time that Duel doesn't measure. On an Apple M1
Max, with macOS and Ruby 3.4, an empty iteration with an
`around_iteration` hook measures less than 100 ns of CPU time and a few
hundred instructions more than an empty iteration without one, and no
more allocations. It also takes from 2 µs to 50 µs longer to run,
depending on how busy the machine is, mostly to read the CPU's
instruction counter, which takes a system call on macOS. Use
`around_iteration` for iterations that take tens of microseconds or
more, such as a database write. For cheaper work, give the block a
parameter, and prepare each sample's work in `untimed`.

## Measure the work that a benchmark leaves for later

Some of the work that a benchmark starts runs later, such as jobs that
it enqueues, or messages that it broadcasts. To measure that work as
part of the benchmark, give an `after_iterations` hook that does it
now:

```ruby
Duel.configure do |c|
  c.after_iterations { MyJobs.run_pending } # measured: the jobs are the benchmark's work
end
```

`after_iterations` is the one hook that Duel measures. It runs inside
the timed part of each sample, after the sample's iterations, and Duel
measures it with them. For a benchmark with an `around_iteration` hook,
it runs inside each iteration, after the iteration's own work, so that
what the hook undoes after the iteration is still there for the pending
work. Its work counts as the benchmark's, in every metric and in a
regression's profile.

## Share code between benchmarks

Put code that several files share in `duel/duel_helper.rb`, and require
it from each file, the same way that tests require `test_helper.rb`.
Every benchmark can call the methods that the helper defines at its top
level. Instance variables that those methods set belong to the
benchmark that calls them:

```ruby
# duel/duel_helper.rb
def document(size) = "[" + (["1"] * size).join(",") + "]"

def build_parser = @parser = MyParser.new(strict: true)

# duel/parser_duel.rb
require_relative "duel_helper"

duel("parse: a thousand numbers") { MyParser.parse(document(1000)) }

duel "parse: strictly" do
  once { build_parser }
  @parser.parse("[1]")
end
```

A helper can have any name except those of the methods that Duel gives
benchmarks: `duel`, `duel_process`, `once`, `untimed`, the hooks
(`setup`, `teardown`, `before_sample`, `around_iteration`, and
`after_iterations`), and any that a plugin used in `.duel.rb` adds.
Duel's method would hide a helper of the same name, so the worker
fails, and names the helper's file and line.

## Give both versions the same work

Each version's workers load your benchmarks with that version's code,
so a benchmark compares like with like only where both versions are
given the same work.

Build a benchmark's inputs without the code it measures. A JSON
parser's benchmark that builds its document with the library's own
`dump` parses whatever each version dumps: where a change makes `dump`
write something else, the two versions parse different documents, and
the comparison measures that, not the parser. Write the input out, read
it from a file, or build it with code that both versions share, such as
Ruby's own.

```ruby
# duel/parser_duel.rb
DOCUMENT = File.read(File.join(__dir__, "fixtures", "document.json"))

duel("parse: a document") { MyParser.parse(DOCUMENT) }
```

Every worker loads every file of benchmarks, so a setting that changes
the whole process, such as a library's global option or a patch that a
mode installs, changes every benchmark that runs after it, in every
file. Turn it on in the benchmark's own hooks, and put it back in
`teardown`, or benchmark it in a process of its own, with
`duel_process`. Then the benchmarks that don't ask for it measure the
code that they name.

## Choose what a benchmark is judged on

By default, Duel judges each benchmark on its timings and its counts:

- Timings: CPU time, instructions, and the timings of any metric of your
  own.
- Counts: allocations, and any other exact counts.

To change that, give `duel` what to judge, `judge:`, one of these or a
list of them (`judge: %i[timed counted]` by default):

- `:counted`: its counts. Alone, for work that's mostly waiting, too
  slow and light to time, Duel judges the benchmark on its counts over a
  few iterations.
- `:timed`: its timings. Alone, for work done by threads that the
  benchmark starts, which make its counts vary from run to run, Duel
  takes the process's CPU time instead of the benchmark thread's.
- `:peak_memory`: its peak memory too, with its timings: the most
  resident memory that its measured work reached, above where it
  started, or on JRuby, the most of the JVM's heap that it had in use.
  Duel takes each version's lowest peak from three fresh workers. Like
  every other measure, peak memory leaves out what `once` and `untimed`
  blocks leave behind.

```ruby
duel "redis: PING", judge: :counted do
  # ...
end

duel "server: 10 workers", judge: %i[timed peak_memory] do |n|
  # ...
end
```

## Benchmark a whole process

To guard how long your app takes to boot, or your library to load, use
`duel_process`. Each sample starts fresh processes for each version,
in that version's directory and with its environment, and the two
versions take turns, as they do for every other benchmark. Give
`duel_process` a command, or Ruby code to run with `code:`:

```ruby
# duel/boot_duel.rb
duel_process "boot: the app", "bin/rails", "runner", "1"
duel_process "boot: require the library", code: %(require "my_gem")
```

Duel runs a command the way that `Process.spawn` does, so a single
string with spaces runs in a shell. It runs Ruby code on the version's
Ruby, with the version's `lib/` first on the load path.

Duel judges a process benchmark on the following:

- `cpu`: the CPU time that the process took, including the CPU time of
  the processes that it started and waited for.
- `peak_memory`: the most resident memory that the process reached,
  when Duel's runner is CRuby. Duel takes each version's lowest peak.

Each sample is the fastest of a few processes for each version, with
the two versions' processes taking turns: the lowest CPU time, and the
lowest peak memory. Interference from the rest of the machine only ever
adds time, so the fastest of a few is steadier than any one, and fewer
pairs settle the verdict. A sample takes as many processes as take
about a second of CPU time, up to 3, judging by a first pair of
processes that Duel doesn't measure. A short process, whose time varies
the most, gets 3, and an app that takes a second or more to boot gets
1, since its pairs take long enough as they are. To set the number
yourself, pass `runs:`:

```ruby
duel_process "boot: require the library", code: %(require "my_gem"), runs: 5
```

Duel starts and measures the processes from a small Ruby process of its
own, one for each worker, that lasts as long as the worker. It does
nothing else while a process runs, so the CPU time that it reads is the
process's alone, and its own start-up is paid once, not for every
process.

A process that exits with a status other than 0 is an error, and Duel
shows the end of its output. A process benchmark has no profile.

Each process takes a while, so Duel judges a process benchmark after
every pair of samples, and stops as soon as it finds that the
candidate isn't slower. It finds a process benchmark slower only after
a round of 10 pairs, as it does any benchmark, so stopping early never
makes the same code look slower.

A process benchmark doesn't run in a worker, so nothing that runs there
applies to it: hooks, from `.duel.rb` or its file, and the metrics that
plugins add. `duel_process` doesn't take the options of `duel`
(`judge:`, and the hooks, such as `around_iteration:`),
and raises an `ArgumentError` if it's given one.

## Rank alternatives in one version

Where your code picks one of several ways to do the same work, fastest
first (a parser backend, an adapter, an algorithm), `duel_rank` checks
that the order you claim is still the order they measure in. Give it
the entries in your order, fastest first, and a block that runs one
entry, given it, in a file of ranks (`duel/**/*_rank.rb`):

```ruby
# duel/backends_rank.rb
duel_rank "parse: backends", order: MyLib::BACKENDS do |backend|
  once { @input = File.read("test/fixtures/large.xml") } # not timed
  MyLib.parse(@input, backend: backend)                  # timed
end
```

Run it with `duel rank`. It measures each entry against every one
after it, as a pair (here, `parse: backends: ox before libxml`, and so
on), and fails if a later entry is faster than an earlier one, as
surely as `duel` fails a regression: the earlier entry's CPU time over
the later's must be above the limit with 99% confidence, in its first
measurement and in three more, from scratch, in fresh processes.

A pair within the limit is in order, whichever entry is faster, so the
limit is how close two entries may be and sit in either order. Being
within the limit isn't transitive, which is why every pair is measured
and not only neighbors: with the limit at 1.02, three entries each
nearly 2% faster than the one before would pass both checks of
neighbors, though the last is nearly 4% faster than the first. So a rank of n entries measures n(n-1)/2 pairs: 3 for
three entries, 6 for four, 10 for five.

The limit is CPU time's (`c.measure("cpu", limit: ...)`, or else the
run's `--limit`, 1.02 by default) unless the rank gives its own, and
`duel rank` says which it judges by:

```ruby
duel_rank "parse: backends", order: MyLib::BACKENDS, limit: 1.10 do |backend|
  # ...
end
```

### Keep ranks in files of their own

`duel rank` loads the files that `c.ranks` matches
(`duel/**/*_rank.rb` by default), and no others, and `duel` never loads
them. So a rank's file can set up what only a rank needs without slowing
down the workers of `duel`, and a benchmark's file that one of the Rubies
in your rank's matrix can't load (one that sets up a backend that's
CRuby's alone, say) doesn't stop the rank. A rank in a file of
benchmarks fails, saying so, and so does a benchmark in a file of ranks.
A helper that both kinds of file require is loaded by both. A file that
both `c.benchmarks` and `c.ranks` match is a file of ranks where the
glob of benchmarks is the broader: it has a wildcard and matches every
rank in its own directory. So `duel/**/*.rb` leaves your ranks to `duel
rank`, even before there's a benchmark beside them, but `duel/*.rb`
fails, saying so, where there are ranks in `duel/sub/` too. It doesn't
work the other way about: a glob of ranks that's as broad as the
benchmarks', or broader (`duel/**/*.rb`, with the default
`duel/**/*_duel.rb`), fails, saying so, since it would take every
benchmark from `duel`, and `duel` would pass, comparing none.
And a file that the glob of benchmarks leaves to `duel rank`, but that
calls `duel` or `duel_process`, fails, saying so: it holds benchmarks (a
`page_rank.rb`, say, that the default `c.ranks` matches), which `duel`
would otherwise leave out without a word. A file of ranks can call
`duel_rank` through a helper of its own, and a method of another
object's named `duel` (`game.duel`, say): it's a call to the DSL's
`duel` that it can't make.

Every worker of `duel rank` loads the rank's file, and must within
`--timeout`, on a runner as busy as the rank makes it, so keep what it
does as it loads cheap: a `skip:` that checks an entry loads and runs,
not that it gives the right answer on every input (that's your tests'
to say).

### Leave out what this Ruby can't run

Each worker loads your ranks on its Ruby, so a rank can leave out an
entry that Ruby doesn't have. Give `skip:` a lambda that's given each
entry and returns why it can't run (a String), or nil where it can:

```ruby
duel_rank "parse: backends", order: MyLib::BACKENDS, skip: ->(backend) { MyLib.missing(backend) } do |backend|
  # ...
end
```

`duel rank` says what each rank left out, and why, once, before it
measures (`parse: backends leaves ox out: it's CRuby's`), and so do its
Markdown and JSON reports. Each entry is named by its `to_s`, and no two
names may be the same.

### Weigh inputs alike

A rank that measures one input ranks the entries on that input. To rank
them on several (small documents and large ones, flat and deeply
nested), give the rank `cases:`, a Hash of inputs by name (or a list of
them). Each sample runs every case, and the block is given the entry
and the case's input:

```ruby
CASES = {small: File.read("test/fixtures/small.xml"), large: File.read("test/fixtures/large.xml")}.freeze

duel_rank "parse: backends", order: MyLib::BACKENDS, cases: CASES do |backend, xml|
  MyLib.parse(xml, backend: backend)
end
```

An entry is judged by the geometric mean of its cases' CPU times, so
each case counts as much as any other, however long it takes, and the
ratio of two entries' means is the geometric mean of their ratios on
each case: the mean a benchmark script that ranks over several inputs
usually takes. In one block, a large input would outweigh a small one by
as many times as it's larger.

The cases take turns in every sample, so they share the block's `once`,
which runs for the first case alone. Prepare what differs between cases
in `cases:` itself, not in `once`. Duel sizes a sample so that its
quickest case alone takes the time a sample takes, so each case is
timed long enough to measure, and a sample takes as long as that
times the number of cases, or more. It also stops a sample at a second
of CPU time for every case together (less with a short `--timeout`), so
a slow case doesn't take minutes a sample. Cases thousands of times
apart in size can leave the quickest one too short to judge, so the
pair isn't judged: give such a rank cases closer in size. The report
gives each entry's CPU time for an iteration as its cases' geometric
mean, which the ratio is of, and `LONG` goes by the slowest case,
and says how long a sample of every case takes.

### Keep an iteration short

Duel sizes a sample to take about 10 ms of CPU time (each case's, for
a rank with `cases:`), and an iteration can't be split: one that takes a second makes every sample take a
second, and a pair takes a hundred times longer than it needs to, to
settle no more surely. `duel rank` says which pairs have an iteration
over 0.1 s (`LONG parse: backends: ox before rexml: an iteration takes
0.52s ...`). Give such a rank smaller inputs, or fewer of them: a case
of each shape, not every size of each.

### Choose a clock

`duel rank` measures one tree, yours (or `--candidate`'s), with no
baseline: it runs each pair's later entry where `duel` runs the
baseline, and its earlier entry where it runs the candidate, each in
workers of its own. It judges a pair on its CPU time alone, since two
entries' instructions and allocations are theirs to differ in.

By default that's the benchmark thread's CPU time, so a JIT still
compiling an entry measured before, in the same worker, doesn't count
against the next. On CRuby, Duel holds the garbage collector off during
each sample, as it does for `duel`, and collects between samples, so
neither clock counts collection there: an entry that allocates more
pays for allocating, not for collecting. On JRuby and TruffleRuby the
collector can't be held off, and it runs on threads of its own, so with
the thread's clock an entry that allocates more looks cheaper there
than it is, and so does one that hands its work to a thread pool. For a rank of entries whose
allocations differ (parsers, serializers), judge the whole process's CPU
time on those Rubies instead:

```ruby
duel_rank "parse: backends", order: MyLib::BACKENDS, cpu: (RUBY_ENGINE == "ruby") ? :thread : :process do |backend|
  # ...
end
```

Duel warms each pair up until it's steady before it measures, so by
then a JIT is mostly done with what came before. Neither clock counts time an entry spends waiting (on I/O, a
lock, or a sleep), so a rank of entries that mostly wait ranks what
they compute, not how long they take.

### Run it

`duel rank` takes `duel`'s options, but `--base` and `--force` (it
leaves out `DUEL_BASE` and `DUEL_FORCE`, unchecked, which a job that
runs `duel` too may set), and writes its report with `--markdown` and
`--json` (see [A rank's report](json.md#a-ranks-report)), and on GitHub
Actions, to the job's summary. It builds the tree first, as `duel`
builds the candidate (`c.build`).

With a second parameter (a third, with `cases:`), the block runs once a
sample, given the entry (and the case's input) and how many iterations
to do, as a `duel` block with a parameter is. The hooks are `duel`'s,
and run for every entry. A rank's pairs are benchmarks, so `--filter`
picks them by name.

A ranking changes when a Ruby does more often than when your code does,
so a good time to run it is on a schedule, on each Ruby that you support
(setup-ruby takes "4.0" for its latest release):

```yaml
# .github/workflows/rank.yml
name: Rank
on:
  schedule:
    - cron: "0 5 * * 1"
  workflow_dispatch:
jobs:
  rank:
    strategy:
      fail-fast: false
      matrix:
        ruby: ["4.0", "jruby-10.1", "truffleruby"]
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: ruby/setup-ruby@v1
        with:
          ruby-version: ${{ matrix.ruby }}
          bundler-cache: true
      - run: bundle exec duel rank
```

It runs on any event, a push's or a pull request's too, but it costs
more there than `duel` does: it has no baseline, so it never skips a run
where nothing changed, and it measures every pair each time. Where a
change of your own can reorder the entries (one edits the order, or a
backend that your gem ships itself), run it on the pull requests that
change those files as well, with a paths filter. A new release of an
entry reaches the ranking only once Gemfile.lock takes it (the schedule
runs what it locks), so its pull request, Dependabot's, say, is one of
them. The schedule still catches a new Ruby:

```yaml
on:
  schedule:
    - cron: "0 5 * * 1"
  workflow_dispatch:
  pull_request:
    paths:
      - lib/my_lib/backends.rb # the order
      - lib/my_lib/backends/** # the backends the gem ships
      - duel/backends_rank.rb  # the rank
      - Gemfile.lock           # the backends' releases
```

A pull request's ranking fails its check whatever `c.fail_on` says, and
comments on nothing: the report is in the job's summary.
