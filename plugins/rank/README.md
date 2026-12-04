# duel-rank

[![duel-rank](https://github.com/sferik/duel-ruby/actions/workflows/plugin-rank.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-rank.yml)
[![Gem Version](https://badge.fury.io/rb/duel-rank.svg)](https://rubygems.org/gems/duel-rank)

A [Duel](https://github.com/sferik/duel-ruby) plugin: `duel rank`
checks an order that your code claims, fastest first, in one version.
Where your code picks one of several ways to do the same work (a parser
backend, an adapter, an algorithm), `duel_rank` checks that the order
you claim is still the order they measure in.

## Installation

```ruby
# Gemfile
group :development do
  gem "duel-rank"
end
```

## Usage

```ruby
# .duel.rb
Duel.configure { |c| c.use :rank }
```

Give `duel_rank` the entries in your order, fastest first, and a block
that runs one entry, given it, in a file of ranks (`duel/**/*_rank.rb`):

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

## Keep ranks in files of their own

`duel rank` loads the files that `c.files(:rank)` matches
(`duel/**/*_rank.rb` by default), and no others, and `duel` never loads
them. So a rank's file can set up what only a rank needs without slowing
down the workers of `duel`, and a benchmark's file that one of the Rubies
in your rank's matrix can't load (one that sets up a backend that's
CRuby's alone, say) doesn't stop the rank. A rank in a file of
benchmarks fails, saying so, and so does a benchmark in a file of ranks.
A helper that both kinds of file require is loaded by both. A file that
both `c.benchmarks` and `c.files(:rank)` match is a file of ranks where the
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
`page_rank.rb`, say, that the default glob of ranks matches), which `duel`
would otherwise leave out without a word. A file of ranks can call
`duel_rank` through a helper of its own, and a method of another
object's named `duel` (`game.duel`, say): it's a call to the DSL's
`duel` that it can't make.

Every worker of `duel rank` loads the rank's file, and must within
`--timeout`, on a runner as busy as the rank makes it, so keep what it
does as it loads cheap: a `skip:` that checks an entry loads and runs,
not that it gives the right answer on every input (that's your tests'
to say).

## Leave out what this Ruby can't run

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

## Weigh inputs alike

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

## Keep an iteration short

Duel sizes a sample to take about 10 ms of CPU time (each case's, for
a rank with `cases:`), and an iteration can't be split: one that takes a second makes every sample take a
second, and a pair takes a hundred times longer than it needs to, to
settle no more surely. `duel rank` says which pairs have an iteration
over 0.1 s (`LONG parse: backends: ox before rexml: an iteration takes
0.52s ...`). Give such a rank smaller inputs, or fewer of them: a case
of each shape, not every size of each.

## Choose a clock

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

To count what collecting costs on CRuby too, let the collector run
during samples with `c.gc = :anytime` (see [Choose when garbage is
collected](https://github.com/sferik/duel-ruby/blob/main/docs/configuration.md#choose-when-garbage-is-collected)).
Samples get noisier, so a pair close to the limit takes longer to
settle.

Duel warms each pair up until it's steady before it measures, so by
then a JIT is mostly done with what came before. Neither clock counts time an entry spends waiting (on I/O, a
lock, or a sleep), so a rank of entries that mostly wait ranks what
they compute, not how long they take.

## Run it

`duel rank` takes `duel`'s options, but `--base` and `--force` (it
leaves out `DUEL_BASE` and `DUEL_FORCE`, unchecked, which a job that
runs `duel` too may set), and writes its report with `--markdown` and
`--json` (see [The JSON report](#the-json-report)), and on GitHub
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

## The JSON report

`duel rank --json` writes a report of its own. It starts with the same
keys as [a comparison's](https://github.com/sferik/duel-ruby/blob/main/docs/json.md), from `schema` to
`settings`, and `status` is `"passed"`, `"failed"`, `"nothing_to_compare"`
(no rank has a pair, or none matches `--filter`), or `"error"`. Then:

| Key | What it is |
|---|---|
| `kind` | `"rank"`. A comparison's report has no `kind`, and a command of a gem's names its own (see [Add a command](https://github.com/sferik/duel-ruby/blob/main/docs/plugins.md#add-a-command)). |
| `seconds` | How long the ranking took. `null` without one. |
| `root` | The tree that was ranked, as an absolute path. `null` without a ranking. |
| `ruby` | The Ruby it was ranked on, as its `RUBY_DESCRIPTION`. `null` without a ranking. |
| `pairs` | Every pair ranked, in the order Duel found them (see below). |
| `left_out` | Each entry that a rank's `skip:` left out: `rank`, the rank's name, `entry`, the entry's, and `reason`, what `skip:` said. Empty where none was. |
| `cut_short` | As a comparison's. |

Each pair in `pairs`:

| Key | What it is |
|---|---|
| `name` | The pair's name, such as `"parse: backends: ox before libxml"`. |
| `rank`, `earlier`, `later` | The rank's name, and the names of its two entries, in the order the rank claims. |
| `clock` | Whose CPU time it was judged on: `"thread"` (the benchmark thread's) or `"process"`. |
| `verdict` | `"out_of_order"` (the later entry was faster, in every measurement, or in every one so far, where the run reached its time limit before it measured the pair again as often as it usually does: see `cut_short`), `"error"`, `"unsettled"` (too close to its limit to settle, which passes), `"in_order"`, or `"not_timed"` (too little CPU time to judge). |
| `passed` | Whether it wasn't out of order, and didn't fail. |
| `iterations`, `seconds`, `confirmations`, `error` | As a benchmark's. For a pair that looked out of order and was cleared when it was measured again, `iterations` and `seconds` are that measurement's, as `cpu` is. |
| `cpu` | Its CPU time: `ratio`, `interval`, `limit`, `pairs`, `processes`, `verdict` and `unit`, as a timing's, with the earlier entry's for the candidate's and the later's for the baseline's (so a ratio above 1 is the earlier entry slower), and `earlier` and `later`, each entry's median for one iteration (for a pair with `cases:`, a case's geometric mean, which `ratio` is of). For a pair that looked out of order and was cleared when it was measured again, it's the measurement that cleared it. `null` where it wasn't judged. |
