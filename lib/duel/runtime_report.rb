# frozen_string_literal: true

require_relative "report"
require_relative "runtime_comparison"

module Duel
  # The report of `duel runtimes`: how many times slower or faster each
  # runtime is than the first, at every benchmark, as text (the terminal's
  # last lines), Markdown and JSON (documented in docs/json.md).
  # @api private
  class RuntimeReport
    # A run that didn't compare: +status+ ("nothing_to_compare", or
    # "error"), its +exit+ status, and +message+, what it said.
    def self.note(status, exit, message, settings)
      none = [] #: Array[JSONReport::value]
      failed = {} #: Hash[String, String]
      Report.head(status, exit, settings, message:, kind: "runtimes").merge("root" => nil, "baseline" => nil, "runtimes" => none, "not_compared" => failed)
    end

    # +compared+ is each comparison with its results, all with the same
    # baseline, and +failed+ why each other couldn't run, by its runtime, as +settings+ say, and +exit+ the run's status.
    def initialize(compared, failed:, settings:, exit:)
      @compared = compared
      @failed = failed
      @settings = settings
      @exit = exit
      @first = compared.first.first
      # (By name: a benchmark may be defined on one runtime and not
      # another.)
      @results = compared.map { |_, results| results.to_h { |result| [result.name, result] } }
      # (Those timed on every runtime: means of different benchmarks
      # couldn't be compared. But one that timed none has no mean, so it
      # takes none from the others.)
      @timed = @results.map { |results| results.select { |_, result| result.timed.key?("cpu") }.keys }.reject(&:empty?).reduce(:&) || []
    end

    # A table, a column for each runtime, where there's more than one to
    # compare with the first (one's own lines say it all).
    def text
      head, rows, mean = table
      rows = [head, *rows, mean]
      widths = rows.transpose.map { |column| column.map(&:size).max }
      "\nCPU time, next to #{@first.baseline.name}'s:\n" +
        rows.map { |row| "  #{row.zip(widths).map { |cell, width| cell.ljust(width) }.join("  ").rstrip}\n" }.join
    end

    def markdown
      failed = @compared.sum { |_, results| results.count { |result| result.error && !result.unable } }
      mark = @exit.zero? ? Report::PASSED_MARK : Report::FAILED_MARK
      heading = failed.zero? ? "#{names.join(", ")} compared with #{@first.baseline.name}" : "#{Runner.count(failed, "benchmark")} failed"
      head, rows, mean = table
      cells = [head, head.map { "---" }, *rows.map { |row| [Report.code(Report.cell(row.fetch(0)))] + row.drop(1) }, mean]
      rubies = @compared.map { |comparison, _| comparison.described }.reduce(:merge)
      ["### #{mark} Duel: #{Report.escape(heading)}", "CPU time, next to #{Report.code(@first.baseline.name)}'s:",
        cells.map { |row| "| #{row.join(" | ")} |" }.join("\n"),
        (rubies.map { |name, ruby| "- #{Report.code(name)}: #{Report.code(ruby)}" } + notes.map { |note| "- #{Report.escape(note)}" }).join("\n")].join("\n\n") + "\n"
    end

    def to_h
      Report.head(@exit.zero? ? "passed" : "failed", @exit, @settings, kind: "runtimes").merge(
        "root" => @first.root,
        "baseline" => {"name" => @first.baseline.name, "jit" => @first.baseline.jit&.name, "ruby" => @first.rubies.fetch("baseline")},
        "runtimes" => @compared.zip(means).map do |(comparison, results), mean|
          runtime = comparison.candidate
          {"name" => runtime.name, "jit" => runtime.jit&.name, "ruby" => comparison.rubies.fetch("candidate"), "seconds" => comparison.seconds,
           "geometric_mean" => mean, "not_defined" => comparison.undefined, "not_loaded" => comparison.unloaded,
           "compared" => comparison.coverage(results).first, "of" => comparison.coverage(results).last,
           "benchmarks" => results.map { |result| benchmark(result, comparison) }, "cut_short" => comparison.cut_short}
        end,
        "not_compared" => @failed
      )
    end

    private

    def names = @compared.map { |comparison, _| comparison.candidate.name }

    # Each runtime's geometric mean, of the benchmarks timed on every one
    # (that timed any), or nil.
    def means = @results.map { |results| RuntimeComparison.mean(results.slice(*@timed).values) }

    # What each runtime's benchmarks left out, and its errors, a line each.
    def notes
      @compared.flat_map do |comparison, results|
        name = comparison.candidate.name
        comparison.unloaded.flat_map { |runtime, files| files.map { |file, why| "#{file}, which can't load on #{runtime}: #{why}" } } +
          comparison.undefined.flat_map { |runtime, missing| missing.map { |benchmark| "#{benchmark}, which isn't defined on #{runtime}" } } +
          results.filter_map do |result|
            "#{result.name}, on #{comparison.runtime(result).name}: #{RuntimeComparison.why(result)}" if result.error
          end + [comparison.cut_short_note&.then { |note| "#{name}: #{note}" }].compact
      end.uniq + @failed.map { |name, why| "#{name} wasn't compared: #{why.partition("\n").first}" }
    end

    # The table's head (the runtimes), a row for each benchmark (its
    # verdict on each), and their geometric means.
    def table
      every = @compared.flat_map { |comparison, results| results.map(&:name) + comparison.undefined.values.flatten }.uniq
      rows = every.map do |name|
        [name, *@results.map { |results| results[name]&.then { |result| RuntimeComparison.verdict(result) } || "not compared" }]
      end
      of = " (#{@timed.size} of #{every.size})" unless @timed.size == every.size
      [["benchmark", *names], rows, ["geometric mean#{of}", *means.map { |mean| mean ? RuntimeComparison.speed(mean) : "not timed" }]]
    end

    def benchmark(result, comparison)
      timed = result.timed["cpu"]
      # (Read only where it's timed, so measured, with an n.)
      n = result.n #: Integer
      cpu = timed && {"ratio" => timed.fetch("median"), "interval" => timed.fetch("interval"), "verdict" => timed.fetch("verdict"),
                      "baseline" => timed.fetch("baseline").fdiv(n), "runtime" => timed.fetch("candidate").fdiv(n), "unit" => timed.fetch("unit")}
      {"name" => result.name, "cpu" => cpu, "iterations" => result.n, "seconds" => result.seconds, "error" => result.error,
       "cant_run_on" => (comparison.runtime(result).name if result.unable)}
    end
  end
end
