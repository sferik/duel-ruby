# frozen_string_literal: true

require_relative "test_helper"
require "duel/report"

# What a command's reports build on (Duel::Report): Markdown's marks and
# helpers, every JSON report's head, and writing them where they're
# asked for.
class ReportTest < DuelTest
  cover "Duel::Report*"

  def test_code
    assert_equal ["`a`", "``a`b``", "```a``b ```", "`` `a ``", "`` a` ``", "` `", "```a`b``c`d```"],
      ["a", "a`b", "a``b ", "`a", "a`", " ", "a`b``c`d"].map { |text| Duel::Report.code(text) }
  end

  def test_cell
    assert_equal ["a b", "a\\|b", "\\|\\| c ", "a"], ["a\nb", "a|b", "||\nc\n", "a"].map { |text| Duel::Report.cell(text) }
  end

  def test_block
    assert_equal ["```text\na\n```", "```text\na\n```", "````text\n```\n````", "`````text\n````\n`````", "``````text\n````` ```\n``````"],
      ["a", "a\n", "```", "````", "````` ```"].map { |text| Duel::Report.block(text) }
  end

  def test_escape
    assert_equal "a \\\\ \\` \\* \\_ \\[ \\] \\< \\> \\| \\~ \\& \\# (b) c.d -e! f/g",
      Duel::Report.escape("a \\ ` * _ [ ] < > | ~ & # (b) c.d -e! f/g")
  end

  # A run that didn't compare: a heading of its own, and why, in a line
  # (with the whole of a longer reason collapsed).
  def test_note
    assert_equal "### ⬜ Duel: nothing to compare\n\nlib, ext unchanged (v\\*)\n", Duel::Report.note("⬜", "nothing to compare", "lib, ext unchanged (v*)")
    assert_equal "### 🔻 Duel: couldn't compare\n\nbuilding failed:\n\n<details>\n<summary>The whole message</summary>\n\n" \
      "```text\nbuilding failed:\nmake: *** no\n```\n\n</details>\n", Duel::Report.note("🔻", "couldn't compare", "building failed:\nmake: *** no\n")
    assert_equal "### ⬜ Duel: x\n\ny\n", Duel::Report.note("⬜", "x", "y\n"), "a line, ended"
  end

  # Every JSON report starts the same way: its schema, Duel's version,
  # its status and exit status, what it ended with, and the run's
  # settings, then a command's kind of run, where it has one.
  def test_head
    head = Duel::Report.head("failed", 1, settings)

    assert_equal({"schema" => 2, "duel_version" => Duel::VERSION, "status" => "failed", "exit" => 1, "passed_anyway" => nil, "message" => nil,
                  "settings" => {"confidence" => 0.99, "limit" => 1.02, "filter" => "", "jobs" => 1, "processes" => 3, "timeout" => Duel::TIMEOUT,
                                 "time_limit" => 1800.0, "warm" => 0.0, "force" => false, "runtime" => nil}}, head)
    head = Duel::Report.head("error", 2, settings(filter: /a/), message: "duel: oops", kind: "check", passed_anyway: "fail_on")

    assert_equal [%w[schema duel_version status exit passed_anyway message settings kind], "duel: oops", "check", "fail_on", "a"],
      [head.keys, *head.values_at("message", "kind", "passed_anyway"), head.fetch("settings").fetch("filter")]
    assert_equal 2, Duel::JSONReport::SCHEMA
  end

  # Each report is written where it's asked for, the Markdown also to
  # GitHub Actions' job summary, added to it, and each is made only if
  # it's written.
  def test_publish
    made = []
    markdown = -> { (made << :markdown) && "# hi\n" }
    json = -> { (made << :json) && {"status" => "passed"} }
    summary = File.join(tmpdir, "summary.md")
    File.write(summary, "before\n")
    Duel::Report.publish(markdown, json, markdown_path: File.join(tmpdir, "a/r.md"), json_path: File.join(tmpdir, "b/r.json"),
      env: {"GITHUB_STEP_SUMMARY" => summary})

    assert_equal ["# hi\n", %({\n  "status": "passed"\n}\n), "before\n# hi\n"],
      [File.read(File.join(tmpdir, "a/r.md")), File.read(File.join(tmpdir, "b/r.json")), File.read(summary)]
    assert_equal %i[json markdown], made
    made.clear
    Duel::Report.publish(markdown, json, env: {"GITHUB_STEP_SUMMARY" => ""})

    assert_empty made, "nowhere to write: neither made"
    Duel::Report.publish(markdown, json, env: {"GITHUB_STEP_SUMMARY" => summary})

    assert_equal [[:markdown], "before\n# hi\n# hi\n"], [made, File.read(summary)]
    made.clear
    with_env("GITHUB_STEP_SUMMARY" => nil) { Duel::Report.publish(markdown, json, markdown_path: File.join(tmpdir, "c.md")) }

    assert_equal [:markdown], made, "this process's environment, by default"
  end

  def test_the_runtimes_name
    run = settings(runtime: Duel::Runtime.new("plain"))

    assert_equal "plain", Duel::Report.head("passed", 0, run).fetch("settings").fetch("runtime")
  end
end
