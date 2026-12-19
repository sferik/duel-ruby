# frozen_string_literal: true

require_relative "runner"
require_relative "judging"

module Duel
  # Measures every benchmark on two runtimes (see Runtime), on the same
  # code: one, the baseline, and another, the candidate. Two Rubies differ
  # in what they count (objects, instructions), and in how fast they are,
  # so it compares CPU time alone, and says how many times slower or
  # faster the candidate is. Nothing it measures is a regression: it fails
  # only where a benchmark does. `duel runtimes` makes one for each runtime
  # it compares with the first.
  # @api private
  class RuntimeComparison < Runner
    # CPU time alone.
    class Judging < Duel::Judging
      def metrics(_benchmark, measured) = measured.select { |spec| spec.fetch("name") == "cpu" }
    end

    # A comparison's judging.
    JUDGING = Judging.new.freeze

    # How many times slower or faster, for a +ratio+ of CPU times, or "as
    # fast" where that's neither, to two places.
    def self.speed(ratio)
      times = format("%.2f", [ratio, 1 / ratio].max)
      return "as fast" if times == "1.00"

      "#{times}x #{(ratio > 1) ? "slower" : "faster"}"
    end

    # What +result+ says of the candidate: how many times slower or faster
    # it is, "same" within the run's limit, "too close to call" where the
    # timing didn't settle, "not timed" where it took too little, or
    # "skipped" or "error".
    def self.verdict(result)
      return "error" if result.error
      return "skipped" if result.skipped

      timed = result.timed["cpu"] or return "not timed"
      case timed.fetch("verdict")
      when "same" then "same"
      when "unsettled" then "too close to call"
      else speed(timed.fetch("median"))
      end
    end

    # The geometric mean of the ratios of +results+ that were timed, or nil
    # where none was: each counts as much as another, however long it
    # takes.
    def self.mean(results)
      ratios = results.filter_map { |result| result.timed.dig("cpu", "median") }
      Math.exp(ratios.sum { |ratio| Math.log(ratio) } / ratios.size) unless ratios.empty?
    end

    # The runtimes it compares.
    attr_reader :baseline, :candidate

    def initialize(config, settings, baseline, candidate, out:)
      super(config, settings, settings.candidate_dir || config.root, out:)
      @baseline = baseline
      @candidate = candidate
    end

    # Each runtime, by name, with its Ruby (see Runtime#described). Set by
    # #run.
    def described = {baseline.name => baseline.described(rubies.fetch("baseline")), candidate.name => candidate.described(rubies.fetch("candidate"))}

    # The benchmarks, of those --filter matches, that one of the runtimes doesn't define, by
    # the name of the runtime that doesn't. Set by #run.
    def undefined = {baseline.name => only_on.fetch("candidate"), candidate.name => only_on.fetch("baseline")}.transform_values { |names| names.grep(settings.filter) }

    # The tree whose code they run.
    def root = File.expand_path(@base_root)

    private

    def sides = {"baseline" => baseline, "candidate" => candidate}.to_h { |name, runtime| [name, Side.new(name, root, nil, nil, nil, runtime)] }

    def judging = JUDGING

    # Those that both define.
    def measurable = super - only_on.fetch("candidate")

    def compare_all
      raise Error, "duel runtimes compares CPU time, which c.measure(\"cpu\", skip: true) leaves out" if config.skip?("cpu")

      super
    end

    def announce(names)
      out.puts "Comparing #{Runner.count(names.size, "benchmark")}, #{settings.jobs} at a time, on #{candidate.name} with #{baseline.name}, in #{root} " \
        "(a #{(settings.confidence * 100).round(1)}% interval, #{interval_over})"
      described.each { |name, ruby| out.puts "  #{name}: #{ruby}" }
      undefined.each { |runtime, missing| missing.each { |name| out.puts "  not compared: #{name}, which isn't defined on #{runtime}" } }
    end

    # Nothing: no ratio is a regression, to be measured again.
    def confirm(_suspects)
    end

    # Nothing: what `duel` does besides (across the board, profiles,
    # improvements) is about two versions of the code.
    def conclude(_results, _names)
    end

    def line(result)
      timed = result.timed["cpu"]
      return super if timed.nil?

      low, high = timed.fetch("interval")
      format("  %-*s %5.1fs n=%-6d cpu %.3f [%.3f, %.3f] %s", width, result.name, result.seconds, result.n, timed.fetch("median"), low, high,
        RuntimeComparison.verdict(result))
    end

    def report(results, _seconds)
      out.puts
      results.select(&:error).each { |result| out.puts "ERROR #{result.name}: #{result.error}" }
      cut_short_note&.then { |note| out.puts "TIME LIMIT: #{note}" }
      mean = RuntimeComparison.mean(results) or return
      out.puts "#{candidate.name}, next to #{baseline.name}: #{RuntimeComparison.speed(mean)} (the geometric mean of its benchmarks)"
    end
  end
end
