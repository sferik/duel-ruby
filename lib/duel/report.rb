# frozen_string_literal: true

require "fileutils"
require "json"
require_relative "version"

module Duel
  # What a command's reports build on, so a gem's (see Duel.command) read
  # as Duel's do: in Markdown, a heading's marks, text as code or as it
  # is (and in a table's cell), and a note of a run that didn't get as far as a verdict, and as
  # JSON, what every report starts with (#head). #publish writes both
  # where they're asked for, and to GitHub Actions' job summary.
  #
  #   markdown = -> { "### #{Duel::Report::PASSED_MARK} Duel: #{Duel::Report.code(name)} checked\n" }
  #   json = -> { Duel::Report.head("passed", 0, settings, kind: "check").merge("checks" => checks) }
  #   Duel::Report.publish(markdown, json, markdown_path: options[:markdown], json_path: options[:json], env: ENV)
  module Report
    # The version of the JSON reports' schema (see docs/json.md), raised
    # for any change that isn't a new key.
    SCHEMA = 2

    # What a heading starts with: a run that passed, one that passed with
    # something faster, one that failed (or couldn't get as far as a
    # verdict), one that failed but was accepted, and one with nothing to
    # judge.
    PASSED_MARK = "🟢"
    IMPROVED_MARK = "💚"
    FAILED_MARK = "🔻"
    ACCEPTED_MARK = "🟡"
    NEUTRAL_MARK = "⬜"

    # The variable GitHub Actions names its job summary's file in.
    STEP_SUMMARY = "GITHUB_STEP_SUMMARY"

    # (Its functions, called on it: Duel::Report.code.)
    extend self

    # +text+ as code, in Markdown: in a span of more backticks than any it
    # has (and spaced from one at either end).
    def code(text)
      ticks = "`" * ([0, *text.scan(/`+/).map(&:size)].max + 1)
      padded = (text.start_with?("`") || text.end_with?("`")) ? " #{text} " : text
      "#{ticks}#{padded}#{ticks}"
    end

    # +text+ for a table's cell, in Markdown: on one line, and with its
    # pipes escaped, which would end the cell, even in a span of code.
    #
    #   Duel::Report.code(Duel::Report.cell("oj|compat")) # => "`oj\\|compat`"
    def cell(text) = text.tr("\n", " ").gsub("|", "\\|")

    # +text+ as it is, in Markdown: what Markdown, or the HTML in it, would
    # take for something else, escaped.
    def escape(text) = text.gsub(/[\\`*_\[\]<>|~&#]/) { |char| "\\#{char}" }

    # +text+ in a fenced block of its own: fenced with more backticks than
    # any run of them it has, three at least.
    def block(text)
      fence = "`" * [3, *text.scan(/`{3,}/).map { |run| run.size + 1 }].max
      "#{fence}text\n#{text.chomp}\n#{fence}"
    end

    # A run that didn't get as far as a verdict: a heading of +mark+ and
    # +title+, and the first line of +reason+, with all of it collapsed if
    # it has more.
    def note(mark, title, reason)
      first, _, rest = reason.partition("\n")
      more = "\n\n<details>\n<summary>The whole message</summary>\n\n#{block(reason)}\n\n</details>" unless rest.empty?
      "### #{mark} Duel: #{title}\n\n#{escape(first)}#{more}\n"
    end

    # What every JSON report starts with: its +status+ ("passed",
    # "failed", "error", or one of a command's own), its +exit+ status,
    # the +message+ it ended with, if any, and the run's +settings+ (see
    # Settings), then its +kind+ (a command's own run: none for `duel`'s),
    # and for `duel`, why a run that failed passed anyway.
    def head(status, exit, settings, message: nil, kind: nil, passed_anyway: nil)
      head = {"schema" => SCHEMA, "duel_version" => VERSION, "status" => status, "exit" => exit, "passed_anyway" => passed_anyway,
              "message" => message, "settings" => {"confidence" => settings.confidence, "limit" => settings.limit, "filter" => settings.filter.source,
                                                   "jobs" => settings.jobs, "processes" => settings.processes, "timeout" => settings.timeout,
                                                   "time_limit" => settings.time_limit, "warm" => settings.warm, "force" => settings.force,
                                                   "runtime" => settings.runtime&.name}}
      kind ? head.merge("kind" => kind) : head
    end

    # Writes the reports where they're asked for: +json+'s to
    # +json_path+ (pretty), and +markdown+'s to +markdown_path+ and to
    # GitHub Actions' job summary (STEP_SUMMARY, in +env+: by default,
    # this process's), each made (each a block that returns it) only if
    # it's written.
    def publish(markdown, json, markdown_path: nil, json_path: nil, env: ENV)
      write(json_path, "#{JSON.pretty_generate(json.call)}\n") if json_path
      summary = env[STEP_SUMMARY].then { |path| path unless path.to_s.empty? }
      return unless markdown_path || summary

      text = markdown.call
      write(markdown_path, text) if markdown_path
      File.write(summary, text, mode: "a") if summary
    end

    private

    # Writes +text+ to +path+, in a directory made for it.
    def write(path, text)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, text)
    end
  end
end
