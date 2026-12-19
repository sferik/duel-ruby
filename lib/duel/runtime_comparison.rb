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

      # (None is new: they run the same code.)
      def new_on_baseline?(_benchmark) = false

      def tries_each? = true

      # (Nor are they reported, and peak memory takes fresh workers, which
      # could fail a benchmark that runs.)
      def counts? = false
    end

    # A comparison's judging.
    JUDGING = Judging.new.freeze

    # What a benchmark that failed says of the candidate, by the version
    # that can't run it (see Result#unable), or nil for an error.
    UNABLE = {"candidate" => "can't run", "baseline" => "not compared", nil => "error"}.freeze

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
    # "can't run" where only it fails, "not compared" where only the
    # baseline does, or "error".
    def self.verdict(result)
      return UNABLE.fetch(result.unable) if result.error

      timed = result.timed["cpu"] or return "not timed"
      case timed.fetch("verdict")
      when "same" then "same"
      when "unsettled" then "too close to call"
      else speed(timed.fetch("median"))
      end
    end

    # The first line of +result+'s error, without the name of the worker
    # that a benchmark that only one runtime can't run failed in.
    def self.why(result)
      error = result.error #: String
      error.partition("\n").first.sub(/\A\w+-\d+:? /, "")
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

    # +since+ is when the run that it's one of several comparisons of
    # started (by the monotonic clock): they share its time limit.
    def initialize(config, settings, baseline, candidate, out:, since: monotonic)
      super(config, settings, settings.candidate_dir || config.root, out:)
      @baseline = baseline
      @candidate = candidate
      @since = since
    end

    # Each runtime, by name, with its Ruby (see Runtime#described). Set by
    # #run.
    def described = {baseline.name => baseline.described(rubies.fetch("baseline")), candidate.name => candidate.described(rubies.fetch("candidate"))}

    # The benchmarks, of those --filter matches, that one of the runtimes doesn't define, by
    # the name of the runtime that doesn't. Set by #run.
    def undefined = {baseline.name => only_on.fetch("candidate"), candidate.name => only_on.fetch("baseline")}.transform_values { |names| names.grep(settings.filter) }

    # The tree whose code they run.
    def root = File.expand_path(@base_root)

    # The files of benchmarks that couldn't be loaded, with why, by the
    # runtime they couldn't be on.
    def unloaded = {baseline.name => broken.fetch("baseline"), candidate.name => broken.fetch("candidate")}

    # The runtime that +result+'s error is of: the one that can't run it
    # (see Result#unable), or else the candidate.
    def runtime(result) = (result.unable == "baseline") ? baseline : candidate

    # How many benchmarks were timed on both, of how many that either
    # defines.
    def coverage(results) = [results.count { |result| result.timed.key?("cpu") }, results.size + undefined.values.sum(&:size)]

    # Whether at least one benchmark was timed on both, and none failed but for
    # those that one of the two can't run.
    def passed?(results) = coverage(results).first.positive? && results.all? { |result| result.error.nil? || result.unable }

    # Finds both runtimes' Rubies, or raises an Error: before a run of
    # several comparisons measures anything, rather than as this one
    # starts.
    def check = find_rubies

    private

    # (Their names, JITs and options make their environments differ: see
    # Runtime.padding.)
    def prepare
      super.tap do |prepared|
        both = prepared.values
        Runtime.padding(both.map(&:with_options)).each_with_index do |added, i|
          side = both.fetch(i)
          side.env = side.env.merge(added)
        end
      end
    end

    def deadline = @since + settings.time_limit

    def sides = {"baseline" => baseline, "candidate" => candidate}.to_h { |name, runtime| [name, Side.new(name, root, nil, {PARTIAL => "1"}, nil, runtime)] }

    def judging = JUDGING

    # Those that both define.
    # (A file that loads on neither is broken, whatever it runs on.)
    def measurable
      both = broken.fetch("candidate").slice(*broken.fetch("baseline").keys)
      unless both.empty?
        raise Error, "can't load on #{baseline.name} or #{candidate.name}: #{both.map { |file, why| "#{file} (#{why})" }.join(", ")}"
      end

      super - only_on.fetch("candidate")
    end

    def compare_all
      raise Error, "duel runtimes compares CPU time, which c.measure(\"cpu\", skip: true) leaves out" if config.skip?("cpu")

      super
    end

    def announce(names)
      out.puts "Comparing #{Runner.count(names.size, "benchmark")}, #{settings.jobs} at a time, on #{candidate.name} with #{baseline.name}, in #{root} " \
        "(a #{(settings.confidence * 100).round(1)}% interval, #{interval_over})"
      described.each { |name, ruby| out.puts "  #{name}: #{ruby}" }
      unloaded.each { |runtime, files| files.each { |file, why| out.puts "  can't load on #{runtime}: #{file} (#{why})" } }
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
      return format("  %-*s can't run on %s", width, result.name, runtime(result).name) if result.unable
      return super if result.error
      return format("  %-*s not timed", width, result.name) unless timed

      low, high = timed.fetch("interval")
      format("  %-*s %5.1fs n=%-6d cpu %.3f [%.3f, %.3f] %s", width, result.name, result.seconds, result.n, timed.fetch("median"), low, high,
        RuntimeComparison.verdict(result))
    end

    def report(results, _seconds)
      out.puts
      unable, errors = results.select(&:error).partition(&:unable)
      errors.each { |result| out.puts "ERROR #{result.name}: #{result.error}" }
      unable.each { |result| out.puts "#{result.name} can't run on #{runtime(result).name}: #{RuntimeComparison.why(result)}" }
      ran, of = coverage(results)
      out.puts "Compared #{ran} of #{Runner.count(of, "benchmark")}" if ran < of
      cut_short_note&.then { |note| out.puts "TIME LIMIT: #{note}" }
      mean = RuntimeComparison.mean(results) or return
      out.puts "#{candidate.name}, next to #{baseline.name}: #{RuntimeComparison.speed(mean)} (the geometric mean of its benchmarks)"
    end
  end
end
