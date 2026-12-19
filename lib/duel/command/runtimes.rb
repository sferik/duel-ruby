# frozen_string_literal: true

require_relative "../cli"
require_relative "../message"
require_relative "../runtime_comparison"
require_relative "../runtime_report"

module Duel
  # The commands of `duel` registered with Duel.command, which `duel
  # NAME` requires from duel/command/NAME.
  module Command
    # `duel runtimes`: compares the same code on two or more runtimes (see
    # Runtime), each with the first. It runs as `duel` does, so it's a
    # CLI, and it sets no step outputs.
    # @api private
    class Runtimes < CLI
      Duel.command("runtimes", self)

      # What `duel runtimes --help` says first.
      USAGE = "Usage: duel runtimes [options] [RUNTIME...]\n\n" \
        "Says how many times slower or faster this tree's benchmarks are on each RUNTIME than on the first. Each is one\n" \
        "that .duel.rb names (c.runtime), or a Ruby's version or path, with + and a JIT if it's to run with one:\n" \
        "ruby-4.0.1+zjit, or +zjit for this Ruby. Without any, it's every one that .duel.rb names, and with one, it's\n" \
        "compared with this Ruby. It leaves out, and lists, what one of two can't run. It fails if a\n" \
        "benchmark works on neither, or none can be compared. Its options are duel's, but --base, --force, --ruby\n" \
        "and --runtime.\n\n"

      # The options that are `duel`'s alone, with the setting each sets.
      DUELS = {"--base" => %i[base base_dir], "--force" => %i[force], "--ruby" => %i[ruby]}.freeze

      # Runs, and returns the exit status: 0 compared, 1 a benchmark
      # failed, 2 couldn't compare. (Its arguments are those after
      # `runtimes`.)
      def run = execute

      private

      # (The runtimes to compare.)
      def arguments(rest)
        @asked = rest
      end

      def settle(settings)
        given = DUELS.select { |_, names| names.any? { |name| settings[name] } }.keys
        given << "--runtime" if @runtime
        raise OptionParser::InvalidOption, "#{given.join(", ")} (duel runtimes compares one tree on the runtimes it's given)" unless given.empty?

        settings
      end

      # Those of the options that are `duel`'s, unchecked: a job that runs
      # `duel` too may set them.
      def left_out_variables = %w[DUEL_BASE DUEL_FORCE DUEL_RUBY DUEL_RUNTIME]

      def usage = USAGE

      def perform(config, settings)
        found = runtimes(config)
        first = found.fetch(0)
        others = found.drop(1)
        Baseline.build(config, settings.candidate_dir || config.root, "the tree")
        since = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        comparisons = others.map { |other| RuntimeComparison.new(config, settings, first, other, out:, since:) }
        # (Each before any is measured, which may take long.)
        comparisons.each(&:check)
        compared, failed = compare(comparisons)
        if failed.empty? && compared.flat_map { |comparison, results| results + comparison.undefined.values.flatten }.empty?
          return nothing("nothing to compare", "no benchmark to compare#{" that matches --filter" unless settings.filter.source.empty?}")
        end

        status = (failed.empty? && compared.reject { |comparison, results| comparison.passed?(results) }.empty?) ? 0 : 1
        report = RuntimeReport.new(compared, failed:, settings:, exit: status)
        out.puts report.text if others.size > 1
        publish(-> { report.markdown }, -> { report.to_h })
        status
      end

      # Runs +comparisons+, and returns those that ran, with their results,
      # and why each of the rest couldn't, by its runtime's name: one whose
      # workers don't start, say, keeps none of what the others measured.
      # (Whatever it raises, as a prepare block may raise anything.) Where
      # none ran, the first one's error is raised.
      def compare(comparisons)
        compared = [] #: Array[RuntimeReport::compared]
        errors = {} #: Hash[String, Exception]
        comparisons.each do |comparison|
          compared << [comparison, comparison.run]
        rescue StandardError, ScriptError => e
          name = comparison.candidate.name
          errors[name] = e
          out.puts "\nERROR #{name} wasn't compared: #{why(e)}"
        end
        errors.each_value { |error| raise error } if compared.empty?

        [compared, errors.transform_values { |error| why(error) }]
      end

      # What +error+ says, after what it is, unless it's one of Duel's.
      def why(error) = error.is_a?(Error) ? Message.text(error.message) : Message.why(error)

      # The runtimes to compare, the first first: those asked for, or else
      # every one that +config+ names, after the runner's Ruby where that's
      # only one.
      def runtimes(config)
        found = @asked.empty? ? config.runtimes.values : @asked.map { |text| Runtime.named(text, config) }
        raise Error, "no runtimes to compare: give two (duel runtimes +yjit +zjit, say), or name them in .duel.rb (c.runtime)" if found.empty?

        twice = found.map(&:name).tally.select { |_, count| count > 1 }.keys
        raise Error, "#{twice.join(", ")} given more than once" unless twice.empty?

        (found.size == 1) ? [Runtime.new("this Ruby", ruby: RbConfig.ruby), *found] : found
      end

      def note(status, exit, message, settings) = RuntimeReport.note(status, exit, message, settings)

      # None: it comments on nothing, and would overwrite the outputs of a
      # `duel` run in the same job (see CLI#outputs).
      def outputs(_status)
      end
    end
  end
end
