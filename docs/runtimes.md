# Test on Ruby runtimes

The same code can be fast on one Ruby and slow on another, and a change
that's faster with YJIT can be slower with ZJIT. A *runtime* is what your
benchmarks run on: a Ruby, the JIT that it runs with, and the options
and environment that it starts with. With runtimes, Duel answers two
questions:

- **Did this change make the code slower on that runtime?**
  `duel --runtime NAME` compares two versions of the code on one runtime,
  and fails if the new one is slower.
- **How does the code compare between runtimes?** `duel runtimes`
  compares one version of the code on each, and reports how much slower
  or faster each one is.

## Name your runtimes

Name the runtimes that your project cares about in `.duel.rb`:

```ruby
Duel.configure do |c|
  c.runtime :interpreter, jit: :none
  c.runtime :yjit, jit: :yjit
  c.runtime :zjit, jit: :zjit
  c.runtime :jruby, ruby: "jruby-10.1.3.0"
  c.runtime :jruby_c1, ruby: "jruby-10.1.3.0", jit: :c1
  c.runtime :java21, ruby: "jruby-10.1.3.0", java_home: "/usr/lib/jvm/java-21"
  c.runtime :zruby, ruby: "zruby-dev", bundle: false
end
```

| Option | What it is |
|---|---|
| `ruby:` | The Ruby: a version, as a `.ruby-version` file names it, installed with rbenv, chruby, mise, or asdf, or the path of any executable that runs Ruby, from the project's root. By default, the Ruby that the benchmarks would run on anyway (see [Run each version on its own Ruby](configuration.md#run-each-version-on-its-own-ruby)). |
| `jit:` | The JIT (see [Choose a JIT](#choose-a-jit)). By default, whatever the Ruby does as it's started. |
| `options:` | More options for the Ruby, as a String or a list of them, such as `"--yjit-call-threshold=10"` or `"-J-Xmx2g"`. They're added to `RUBYOPT`, `JRUBY_OPTS`, or `TRUFFLERUBYOPT`, whichever the Ruby reads. Duel fails for a Ruby that reads none of them, such as ZRuby. They're for the workers alone, and not for what `c.prepare` runs. |
| `env:` | Environment variables, as a Hash. `nil` unsets one. |
| `java_home:` | The JVM that JRuby runs on (`JAVA_HOME`). |
| `bundle:` | `false` to run outside your bundle (see [Give each Ruby its gems](#give-each-ruby-its-gems)). |

You can also type a runtime that you haven't named: a Ruby's version or
path, then `+` and a JIT if you want one, such as `jruby-10.1.3.0`,
`ruby-4.0.1+zjit`, or `jruby-10.1.3.0+c1`. `+zjit` alone is the Ruby
that runs Duel, with ZJIT, whatever `c.ruby` says.

## Choose a JIT

| Ruby | `jit:` | What it does |
|---|---|---|
| CRuby | `:none` | Runs no JIT: the interpreter. |
| | `:yjit` | Runs YJIT. |
| | `:zjit` | Runs ZJIT, on Ruby 4.0 or later. |
| JRuby | `:none` | Turns off JRuby's own compiler, which compiles Ruby to the JVM's bytecode. The JVM still compiles JRuby's interpreter. |
| | `:c1` | Leaves the JVM only C1, its quick compiler. |
| | `:c2` | Leaves the JVM only C2, its optimizing compiler, without the tiers below it. |
| TruffleRuby | `:none` | Turns off its compiler. |

Duel fails, and says which JITs there are, when a Ruby doesn't have the
one that you ask for. On CRuby, it also checks that every worker runs
the JIT that you chose, so a Ruby built without ZJIT, or an app that
turns on YJIT as it boots, can't quietly give you the wrong numbers.

For a JIT that isn't in the table, use a JVM that has it
(`java_home:`), or the JVM's own options (`options:`).

## Catch a regression on a runtime

```sh
duel --runtime zjit
duel --runtime jruby-10.1.3.0
```

Both versions run on that runtime, and everything else is as for `duel`,
including what fails. In CI, run Duel once for each runtime, and set
`DUEL_RUNTIME` where you can't pass an option:

```yaml
strategy:
  fail-fast: false
  matrix:
    runtime: [interpreter, yjit, zjit]
steps:
  # ... (check out the code and set up Ruby)
  - run: bundle exec duel
    env:
      DUEL_RUNTIME: ${{ matrix.runtime }}
```

With [`c.push_base = :last_passed`](configuration.md#compare-a-push-with-the-last-commit-that-passed),
each runtime has a branch of its own that marks the last commit it
passed, such as `duel/passed.zjit/main`, so a commit that passed on one
runtime never hides a regression on another. To accept a regression,
move the branch of the runtime that found it. (In a runtime's name, any
character but a letter, a digit, `_` or `-` becomes `-` there.)

A matrix job can't mark them all: GitHub keeps one `passed` output for
the whole matrix, the last one set. So give each runtime jobs of its own
there, which Duel's
[reusable workflows](ci.md#call-duels-reusable-workflows) make short:

```yaml
jobs:
  zjit:
    uses: sferik/duel-ruby/.github/workflows/duel.yml@v0.4.0
    permissions:
      contents: read
      pull-requests: read
    with:
      report: zjit
      setup: echo "DUEL_RUNTIME=zjit" >> "$GITHUB_ENV"
  zjit-push:
    needs: zjit
    if: ${{ !cancelled() && github.event_name == 'push' }}
    uses: sferik/duel-ruby/.github/workflows/duel-push.yml@v0.4.0
    permissions:
      contents: write
    with:
      comment: ${{ needs.zjit.outputs.comment }}
      status: ${{ needs.zjit.outputs.status }}
      passed: ${{ needs.zjit.outputs.passed }}
      result: ${{ needs.zjit.result }}
      report: zjit
  # ... (and the same two jobs for each other runtime)
```

## Compare runtimes

```sh
duel runtimes                    # every one that .duel.rb names
duel runtimes yjit zjit          # these two
duel runtimes +yjit              # YJIT, with the Ruby that runs Duel as it is
```

Each is compared with the first, and with more than two, a table shows
them all:

```
CPU time, next to interpreter's:
  benchmark        yjit          zjit
  loop             6.91x faster  1.78x faster
  strings          1.24x faster  1.15x faster
  geometric mean   2.93x faster  1.43x faster
```

- **It compares CPU time alone.** Rubies count objects and instructions
  differently, so those counts can't be compared. Process benchmarks are
  compared on their process's CPU time. A benchmark that's judged on its
  counts alone (`judge: :counted`) is run, but not timed.
- **No ratio fails it.** It fails when a benchmark doesn't work on either
  runtime, when the run reaches its time limit, or when nothing could be
  timed on both. It also fails when a runtime doesn't start, but still
  reports the others.
- **`--time-limit` is for the whole run**, however many runtimes there
  are. Raise it for many of them, and list those that matter most first.
- **It runs one tree:** yours as it is, or `--candidate`'s. You need no
  copy of it.
- **Native extensions aren't built for each Ruby.** Duel builds the tree
  once, with the Ruby that runs Duel, and an extension built for one Ruby
  doesn't load on another. Compare JITs on one Ruby, or use a library
  that loads the build for the Ruby that it's on.

It takes `duel`'s options, such as `--filter`, `--warm`, `--markdown`,
and `--json` (see
[The report of `duel runtimes`](json.md#the-report-of-duel-runtimes)).

Where either runtime is JRuby or TruffleRuby, Duel warms both up for up
to a minute, until they're steady. JRuby's timings vary more between
processes than CRuby's do, so small differences are more often too close
to call there.

## See what a runtime can't run

When a file of benchmarks doesn't load on one of the two (it raises,
exits, or runs out of stack), or a benchmark raises an error, crashes or
hangs there, `duel runtimes` compares the rest, and says what's missing
and why. It leaves out every benchmark of a file that doesn't load, even
those above the line that fails, as they may need what comes after it:

```
  can't load on zruby: duel/logger_duel.rb (LoadError: cannot load such file -- logger)
  not compared: logs, which isn't defined on zruby
  counts objects                                   can't run on zruby
  loop                                               0.8s n=5      cpu 3.023 [2.926, 3.090] 3.02x slower

counts objects can't run on zruby: NoMethodError: undefined method 'stat' for module GC
Compared 1 of 3 benchmarks
```

When a benchmark fails on one, Duel has the other do all that the first
had done of it. Where it fails there too, the benchmark is broken, and so
the run fails. So is a process benchmark that then runs where it had
failed, as it fails at random. (Another that fails at random may still
pass on the other, and be listed as a gap.) A file that loads on neither is an error too. And
`duel`, with `--runtime` or without, stays strict: there, a file that
doesn't load may be a regression.

To leave a benchmark out yourself, ask what it's running on. A file of
benchmarks is Ruby, and `Duel.runtime` is the runtime's name, as a
String, or `nil` without one:

```ruby
duel("parse: coerced") { MyLib.coerce(INPUT) } unless RUBY_ENGINE == "zruby"
duel("parse: natively") { MyLib.native_parse(INPUT) } unless Duel.runtime == "jruby_c1"
```

`duel runtimes` lists the benchmarks that only one of the runtimes
defines, and leaves them out of the geometric mean.

## Give each Ruby its gems

Under `bundle exec`, every runtime loads your bundle, so install it for
each Ruby. With `bundle: false`, a runtime runs outside the bundle: its
Ruby starts without Bundler, and loads the gems installed for it as
`require` finds them. Use that for a Ruby that can't run Bundler, or for
a library that needs no gems. Your `.duel.rb` runs there too, so the
plugins that it uses must load without the bundle.

## Test on a Ruby that's still being written

A new Ruby may not run Bundler, or everything that your library uses.
ZRuby, for one, reads neither `RUBYOPT` nor `RUBYLIB`, and as of December
2026 it has no `logger` and can't load Bundler. Give `ruby:` the path of
a script that starts it with what it needs:

```sh
#!/bin/sh
exec "$HOME/.rbenv/versions/zruby-dev/bin/ruby" -I/path/to/logger/lib -r/path/to/compat.rb "$@"
```

```ruby
c.runtime :zruby, ruby: "script/zruby", bundle: false
```

Duel starts the script as it starts any Ruby, with the same arguments.
Keep two things in mind:

- **Duel's workers load on it too**, so it must run `Marshal`,
  `socket`, and RubyGems. A worker that can't load prints why.
- **Watch its memory.** If its garbage collector doesn't free much yet,
  a worker grows for as long as it measures, and Duel can't cap that.
  Use `--jobs 1`, and `--filter` to measure a few benchmarks at a time.
