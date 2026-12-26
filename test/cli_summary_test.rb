# frozen_string_literal: true

require_relative "test_helper"

# The report in Markdown (see Duel::Summary): written to --markdown's
# file, and added to GitHub Actions' job summary (GITHUB_STEP_SUMMARY),
# whatever the run's outcome. And as JSON (see Duel::JSONReport), to
# --json's file.
class CLISummaryTest < DuelTest
  cover "Duel::CLI*"

  def cli(*argv, env: {}) = Duel::CLI.new(argv, env: env, out: (@out = StringIO.new), err: (@err = StringIO.new))

  def markdown = File.join(tmpdir, "out", "duel.md")

  def json = File.join(tmpdir, "json", "duel.json")

  # The JSON report written.
  def written = JSON.parse(File.read(json))

  # A run against a directory, with the runner (+passed+ or not, and
  # +faster+ or not), the Summary and the JSONReport faked: the Summary's
  # arguments go in @summarized, and the JSONReport's in @reported.
  def run_faked(*argv, passed: true, faster: false, errors: false, env: {})
    runner = Object.new
    runner.define_singleton_method(:run) { [:results] }
    runner.define_singleton_method(:passed?) { |_| passed }
    runner.define_singleton_method(:faster?) { |results| results == [:results] && faster }
    runner.define_singleton_method(:errors?) { |results| results == [:results] && errors }
    @summarized = summarized = []
    made = Object.new
    made.define_singleton_method(:markdown) { "MARKDOWN\n" }
    summary = ->(*args, **options) { (summarized << [*args, options]) && made }
    @reported = reported = []
    report = Object.new
    report.define_singleton_method(:to_h) { {"status" => "passed", "seconds" => 1.5} }
    json_report = ->(*args, **options) { (reported << [*args, options]) && report }
    base = FileUtils.mkdir_p(File.join(tmpdir, "base")).first
    stub(Duel::Runner, :new, ->(*) { runner }) do
      stub(Duel::Summary, :new, summary) do
        stub(Duel::JSONReport, :new, json_report) { Dir.chdir(tmpdir) { cli("--base", base, *argv, env: env).run } }
      end
    end
  end

  def test_json_to_a_file
    assert_equal 1, run_faked("--json", json, passed: false)
    assert_equal "{\n  \"status\": \"passed\",\n  \"seconds\": 1.5\n}\n", File.read(json), "in a directory made for it"
    assert_empty @summarized, "no Markdown made"
    runner, results, options = @reported.first

    assert_equal [:results], results
    assert_equal %i[errors? faster? passed? run], runner.singleton_methods.sort
    assert_equal [1, File.join(tmpdir, "base")], [options.fetch(:exit), options.fetch(:settings).base_dir]
    base = {"ref" => nil, "commit" => nil, "root" => File.join(tmpdir, "base")}

    assert_equal [base, {"commit" => nil, "uncommitted_changes" => nil, "root" => Dir.chdir(tmpdir) { Dir.pwd }}],
      options.values_at(:baseline, :candidate)
    assert_equal 0, run_faked("--json", "json/duel.json", "--markdown", markdown)
    assert_equal [0, "passed", "MARKDOWN\n"], [@reported.first.last.fetch(:exit), written.fetch("status"), File.read(markdown)],
      "relative to where it ran, and with Markdown too"
  end

  def test_markdown_to_a_file
    assert_equal 1, run_faked("--markdown", markdown, passed: false)
    assert_equal "MARKDOWN\n", File.read(markdown), "in a directory made for it"
    runner, results, options = @summarized.first

    assert_equal [:results], results
    assert_equal %i[errors? faster? passed? run], runner.singleton_methods.sort
    assert_equal File.join(tmpdir, "base"), options.fetch(:settings).base_dir
    assert_equal ["`#{File.join(tmpdir, "base")}`", "`#{Dir.chdir(tmpdir) { Dir.pwd }}`"], options.values_at(:baseline, :candidate),
      "directories, as code"
    assert_equal 0, run_faked("--markdown", markdown)
    assert_equal "MARKDOWN\n", File.read(markdown), "replaced"
  end

  def test_relative_to_where_it_ran
    run_faked("--markdown", "out/duel.md")

    assert_equal "MARKDOWN\n", File.read(markdown)
  end

  # On GitHub Actions, added to the job's summary (an empty variable is
  # unset).
  def test_the_job_summary
    summary = File.join(tmpdir, "summary.md")
    File.write(summary, "before\n")
    run_faked(env: {"GITHUB_STEP_SUMMARY" => summary})

    assert_equal "before\nMARKDOWN\n", File.read(summary)
    refute_path_exists markdown
    run_faked("--markdown", markdown, env: {"GITHUB_STEP_SUMMARY" => summary})

    assert_equal ["before\nMARKDOWN\nMARKDOWN\n", "MARKDOWN\n"], [File.read(summary), File.read(markdown)]
    run_faked(env: {"GITHUB_STEP_SUMMARY" => ""})

    assert_empty @summarized, "not made for nowhere"
  end

  def test_none_asked_for
    run_faked

    assert_empty @summarized
    assert_empty @reported
  end

  # Writes a .duel.rb, in the directory runs run in, of +settings+.
  def configure(settings) = File.write(File.join(tmpdir, ".duel.rb"), "Duel.configure do |c|\n  #{settings}\nend\n")

  def git_repo
    repo = FileUtils.mkdir_p(File.join(tmpdir, "repo")).first
    FileUtils.mkdir_p(File.join(repo, "lib"))
    File.write(File.join(repo, "lib", "a.rb"), "")
    FileUtils.mkdir_p(File.join(repo, "duel"))
    File.write(File.join(repo, "duel", "a_duel.rb"), "")
    @git = ->(*args) { system("git", "-C", repo, "-c", "user.email=t@example.com", "-c", "user.name=t", *args, out: File::NULL) }
    @git.call("init", "-q", "-b", "main")
    @git.call("add", "-A")
    @git.call("commit", "-qm", "one")
    repo
  end

  def short(repo, ref = "HEAD") = IO.popen(["git", "-C", repo, "rev-parse", "--short", ref], &:read).chomp

  # A run that has nothing to compare says so, in Markdown too: no
  # release, or nothing changed.
  def test_nothing_to_compare
    repo = git_repo
    status = Dir.chdir(repo) { cli("--base", "last-release", "--markdown", markdown, "--json", json).run }

    assert_equal 0, status
    assert_equal "### ⬜ Duel: no release to compare against\n\nno release tag (v\\*) before HEAD to compare against\n", File.read(markdown)
    assert_equal ["nothing_to_compare", "duel: no release tag (v*) before HEAD to compare against"], written.values_at("status", "message")
    @git.call("commit", "-q", "--allow-empty", "-m", "two")
    Dir.chdir(repo) { cli("--base", "HEAD^", "--markdown", markdown).run }

    assert_equal "### ⬜ Duel: nothing to compare\n\nlib, ext, duel, .duel.rb, .config/duel.rb, .config/duel/config.rb unchanged since the baseline, so there's nothing to compare " \
      "(--force to anyway)\n", File.read(markdown)
    Dir.chdir(repo) { cli("--base", "HEAD^", "--json", json, "--limit", "1.05").run }

    assert_equal ["nothing_to_compare", 0, "duel: lib, ext, duel, .duel.rb, .config/duel.rb, .config/duel/config.rb unchanged since the baseline, so there's nothing to compare (--force to anyway)",
      []], written.values_at("status", "exit", "message", "benchmarks")
    assert_in_delta 1.05, written.dig("settings", "limit")
  end

  # A run that can't compare says why, in Markdown too, but not an option
  # it doesn't know.
  def test_couldnt_compare
    repo = git_repo

    assert_equal 2, Dir.chdir(repo) { cli("--base", "nope", "--force", "--markdown", markdown).run }
    assert_match(/\A### 🔻 Duel: couldn't compare\n\ngit rev-parse nope\^\{commit\} failed: fatal: .*\n\n<details>\n<summary>The whole message<\/summary>\n\n```text\ngit rev-parse nope/,
      File.read(markdown))
    summary = File.join(tmpdir, "summary.md")

    assert_equal 2, cli("--nope", env: {"GITHUB_STEP_SUMMARY" => summary}).run
    refute_path_exists summary
    assert_equal 2, Dir.chdir(repo) { cli("--base", "nope", "--force", "--json", json).run }
    assert_equal ["error", 2], written.values_at("status", "exit")
    assert_match(/\Aduel: git rev-parse nope/, written.fetch("message"))
    FileUtils.rm_f(json)

    assert_equal 2, cli("--json", json, "--nope").run
    assert_equal 2, cli("--json", json, "--jobs", "x").run
    refute_path_exists json, "not for a command line that isn't valid"
  end

  # Whether the workflow comments, by when it does and the run's status
  # (or faster, for one that passed with a benchmark faster): a new
  # comment, one only if the last it posted had another status, or none.
  def test_whether_to_comment
    statuses = %w[passed faster failed nothing_to_compare error]
    decided = Duel::Config::COMMENTS.to_h { |mode| [mode, statuses.map { |status| Duel::CLI.comment(mode, status) }] }

    assert_equal({always: %w[post post post post post], results: %w[post post post change post], changes: %w[change post post change post],
                  failures: %w[change change post change post], improvements: %w[change post change change change],
                  never: %w[none none none none none]}, decided)
    assert_equal({"passed" => "passed", "failed" => "failed", "error" => "failed", "nothing_to_compare" => "neutral"}, Duel::CLI::MARKED)
    assert_predicate Duel::CLI::COMMENTED, :frozen?
    assert_predicate Duel::CLI::MARKED, :frozen?
  end

  # A regression the label accepts is commented on as a run that passed
  # would be: by default, only where the last comment's status isn't its
  # own, since whoever added the label knows.
  def test_commenting_on_an_accepted_regression
    output = File.join(tmpdir, "output")
    outputs = lambda do |*argv, labels:, errors: false|
      File.write(output, "")
      run_faked(*argv, passed: false, errors: errors, env: {"DUEL_LABELS" => labels, "GITHUB_EVENT_NAME" => "pull_request", "GITHUB_OUTPUT" => output})
      File.read(output)
    end

    assert_equal "comment=change\nstatus=failed\nregression=accepted\n", outputs.call(labels: %(["duel: accept"]))
    assert_equal "comment=post\nstatus=failed\n", outputs.call(labels: %(["bug"])), "not accepted"
    assert_equal "comment=change\nstatus=failed\n", outputs.call(labels: %(["duel: accept"]), errors: true), "a benchmark failed: no regression to accept"
    configure("c.comment = :results")

    assert_equal "comment=post\nstatus=failed\nregression=accepted\n", outputs.call(labels: %(["duel: accept"])), "as a pass would be"
    configure("c.comment = :never")

    assert_equal "comment=none\nstatus=failed\nregression=accepted\n", outputs.call(labels: %(["duel: accept"]))
  end

  # On GitHub Actions, the step's outputs say whether the workflow
  # comments, and the run's status, as c.comment says.
  def test_the_step_outputs
    output = File.join(tmpdir, "output")
    File.write(output, "before=1\n")
    run_faked("--json", json, env: {"GITHUB_OUTPUT" => output})

    assert_equal "before=1\ncomment=change\nstatus=passed\n", File.read(output), "added to"
    assert_equal [true, 0, nil], @reported.first.last.values_at(:passed, :exit, :passed_anyway), "the JSON report's"
    File.write(output, "")
    configure("c.comment = :always")
    run_faked(env: {"GITHUB_OUTPUT" => output})
    run_faked(passed: false, env: {"GITHUB_OUTPUT" => output})

    assert_equal "comment=post\nstatus=passed\ncomment=post\nstatus=failed\n", File.read(output)
    configure("c.comment = :never")
    File.write(output, "")
    run_faked(passed: false, env: {"GITHUB_OUTPUT" => output})
    configure("c.comment = :results")
    run_faked(passed: false, env: {"GITHUB_OUTPUT" => output})

    assert_equal "comment=none\nstatus=failed\ncomment=post\nstatus=failed\n", File.read(output), "as c.comment says"
    run_faked(env: {"GITHUB_OUTPUT" => ""})

    assert_equal "comment=none\nstatus=failed\ncomment=post\nstatus=failed\n", File.read(output), "nowhere: not on GitHub Actions"
  end

  # A run that passed with a benchmark faster says so, and is commented
  # on as faster, so a comment that says it was is never left as the
  # last one when it isn't anymore.
  def test_the_step_outputs_of_a_run_faster
    output = File.join(tmpdir, "output")
    outputs = lambda do |**options|
      File.write(output, "")
      run_faked(**options, env: {"GITHUB_OUTPUT" => output})
      File.read(output)
    end

    assert_equal "comment=change\nstatus=passed\nfaster=true\n", outputs.call(faster: true), "by default, as it changes"
    assert_equal "comment=change\nstatus=passed\n", outputs.call
    configure("c.comment = :changes")

    assert_equal "comment=post\nstatus=passed\nfaster=true\n", outputs.call(faster: true)
    assert_equal "comment=change\nstatus=passed\n", outputs.call
    assert_equal "comment=post\nstatus=failed\n", outputs.call(passed: false)
    configure("c.comment = :improvements")

    assert_equal "comment=post\nstatus=passed\nfaster=true\n", outputs.call(faster: true)
    assert_equal "comment=change\nstatus=failed\n", outputs.call(passed: false)
  end

  # Where only a pull request fails (c.fail_on), a
  # regression on GitHub Actions outside one passes, with a warning, and
  # a push's commit gets the comment that c.comment says. Elsewhere, and
  # by default, it fails, and a push gets no comment.
  def test_failing_only_on_a_pull_request
    output = File.join(tmpdir, "output")
    outcome = lambda do |*argv, event: "push", passed: false|
      File.write(output, "")
      env = {"GITHUB_OUTPUT" => output, "GITHUB_EVENT_NAME" => event}
      [run_faked(*argv, "--json", json, passed: passed, env: env), File.read(output), @reported.first.last.fetch(:exit), @out.string.lines.grep(/warning/).join]
    end
    warning = "::warning::Duel: slower, but only a pull request fails (c.fail_on), so this push passes\n"

    assert_equal [1, "comment=none\nstatus=failed\n", 1, ""], outcome.call, "by default"
    configure("c.fail_on = :pull_requests")

    assert_equal [0, "comment=post\nstatus=failed\n", 0, warning], outcome.call
    assert_equal [0, "comment=change\nstatus=passed\n", 0, ""], outcome.call(passed: true)
    assert_equal [1, "comment=post\nstatus=failed\n", 1, ""], outcome.call(event: "pull_request")
    assert_equal [1, "comment=post\nstatus=failed\n", 1, ""], outcome.call(event: "pull_request_target")
    assert_equal [1, "comment=post\nstatus=failed\n", 1, ""], outcome.call(event: "merge_group")
    assert_equal [0, "comment=post\nstatus=failed\n", 0, warning.sub("push", "schedule")], outcome.call(event: "schedule")
    assert_equal [1, "comment=post\nstatus=failed\n", 1, ""], outcome.call(event: ""), "not on GitHub Actions"
    outcome.call("--markdown", markdown)

    assert_equal "Only a pull request fails (`c.fail_on`), so this push passes.", @summarized.first.last.fetch(:note)
    assert_equal [false, "fail_on"], @reported.first.last.values_at(:passed, :passed_anyway), "the JSON report's, of why"
    run_faked(passed: false, errors: true, env: {"GITHUB_OUTPUT" => output, "GITHUB_EVENT_NAME" => "push"})

    assert_includes @out.string, warning.sub("slower", "failed"), "a benchmark that failed isn't slower"
    configure("c.fail_on = :every_run")

    assert_equal [1, "comment=none\nstatus=failed\n", 1, ""], outcome.call, "every run"
    assert_equal({"PULL_REQUESTS" => %w[pull_request pull_request_target merge_group], "frozen" => true},
      {"PULL_REQUESTS" => Duel::CLI::PULL_REQUESTS, "frozen" => Duel::CLI::PULL_REQUESTS.frozen?})
  end

  # A pull request labeled as c.accept_label says (DUEL_LABELS: "duel:
  # accept" by default) passes a regression, with a warning, and a note
  # in the report. With c.accept_label = nil, or without the label, it
  # fails.
  def test_accepting_a_regression_with_a_label
    outcome = lambda do |labels, env: {}|
      run_faked("--markdown", markdown, passed: false, env: {"DUEL_LABELS" => labels, "GITHUB_EVENT_NAME" => "pull_request"}.merge(env))
      [@summarized.first.last.fetch(:note), @summarized.first.last.fetch(:accepted), @out.string.lines.grep(/warning/).join]
    end
    accepted = ["Accepted with the `duel: accept` label.", true, "::warning::Duel: slower, but accepted with the duel: accept label\n"]

    File.write(File.join(tmpdir, ".duel.rb"), %(Duel.configure { |c| c.accept_label = nil }\n))

    assert_equal 1, run_faked("--markdown", markdown, passed: false, env: {"DUEL_LABELS" => %(["duel: accept"])}), "with c.accept_label = nil"
    assert_nil @summarized.first.last.fetch(:note)
    assert_equal 1, run_faked(passed: false, env: {"DUEL_LABELS" => "[null]"}), "with c.accept_label = nil, a null label isn't one"
    File.delete(File.join(tmpdir, ".duel.rb"))

    assert_equal 0, run_faked("--json", json, passed: false, env: {"DUEL_LABELS" => %(["bug", "duel: accept"])})
    assert_equal [false, 0, "accept_label"], @reported.first.last.values_at(:passed, :exit, :passed_anyway), "the JSON report's"
    assert_equal accepted, outcome.call(%(["bug", "duel: accept"]))
    assert_equal accepted, outcome.call(%(["duel: accept"]), env: {"GITHUB_EVENT_NAME" => "push"}), "a push, by its pull request's"
    assert_equal 1, run_faked(passed: false, env: {"DUEL_LABELS" => %(["bug"])}), "not the label"
    assert_equal [nil, nil, ""], outcome.call(%(["bug"]))
    assert_equal 1, run_faked(passed: false, env: {"DUEL_LABELS" => %("duel: accept")}), "not an array"
    assert_equal 1, run_faked(passed: false, env: {"DUEL_LABELS" => "[duel: accept"}), "not JSON"
    assert_equal 1, run_faked(passed: false), "no labels"
    assert_equal 0, run_faked("--markdown", markdown, env: {"DUEL_LABELS" => %(["duel: accept"])}), "passed anyway"
    assert_nil @summarized.first.last.fetch(:note)
  end

  # On GitLab CI, a merge request is a pull request, and where only a
  # merge request fails, a regression elsewhere warns: it exits with
  # WARNED, which the job lets fail. A merge request's labels accept a
  # regression, and the outputs are written as variables to DUEL_OUTPUT.
  def test_on_gitlab
    output = File.join(tmpdir, "duel.env")
    configure("c.fail_on = :pull_requests")
    gitlab = lambda do |source, *argv, passed: false, faster: false, env: {}|
      File.write(output, "")
      File.write(output, "BEFORE=1\n") if env.key?("BEFORE")
      exit = run_faked(*argv, passed: passed, faster: faster,
        env: {"GITLAB_CI" => "true", "CI_PIPELINE_SOURCE" => source, "DUEL_OUTPUT" => output}.merge(env))
      [exit, File.read(output), @out.string.lines.grep(/slower, but/).join]
    end
    warned = "duel: slower, but only a pull request fails (c.fail_on), so this push passes\n"

    assert_equal [1, "DUEL_COMMENT=post\nDUEL_STATUS=failed\n", ""], gitlab.call("merge_request_event"), "a merge request"
    assert_equal [3, "DUEL_COMMENT=post\nDUEL_STATUS=failed\n", warned], gitlab.call("push")
    assert_equal [3, "DUEL_COMMENT=post\nDUEL_STATUS=failed\n", warned.sub("push", "schedule")], gitlab.call("schedule")
    assert_equal [0, "DUEL_COMMENT=change\nDUEL_STATUS=passed\n", ""], gitlab.call("push", passed: true)
    assert_equal [0, "DUEL_COMMENT=change\nDUEL_STATUS=passed\nDUEL_FASTER=true\n", ""], gitlab.call("push", passed: true, faster: true)
    assert_equal [1, "DUEL_COMMENT=post\nDUEL_STATUS=failed\n", ""], gitlab.call("push", env: {"GITLAB_CI" => ""}), "not GitLab CI"
    assert_equal 1, gitlab.call("", env: {"CI_PIPELINE_SOURCE" => ""}).first, "no pipeline source: not CI"
    assert_equal "BEFORE=1\nDUEL_COMMENT=change\nDUEL_STATUS=passed\n", gitlab.call("push", passed: true, env: {"BEFORE" => "1"})[1], "added to"
    configure("c.fail_on = :every_run")

    assert_equal [1, "DUEL_COMMENT=none\nDUEL_STATUS=failed\n", ""], gitlab.call("push")
    configure("c.fail_on = :pull_requests")
    labeled = {"CI_MERGE_REQUEST_LABELS" => "bug,duel: accept"}

    assert_equal 0, gitlab.call("merge_request_event", env: labeled).first, "accepted, by the merge request's labels"
    assert_equal 1, gitlab.call("merge_request_event", env: labeled.merge("DUEL_LABELS" => "[]")).first, "DUEL_LABELS first"
    assert_equal 1, gitlab.call("merge_request_event", env: {"CI_MERGE_REQUEST_LABELS" => "bug,duel: accepted"}).first, "by name"
  end

  # On Buildkite, as on GitLab CI: where only a pull request fails, a
  # regression outside one (a push, a schedule, or a tag's build, which
  # is no push) warns, with WARNED, which the step soft-fails on. A pull
  # request's labels (BUILDKITE_PULL_REQUEST_LABELS) accept a regression.
  def test_on_buildkite
    output = File.join(tmpdir, "duel.env")
    configure("c.fail_on = :pull_requests")
    bk = lambda do |source, pr: "false", env: {}|
      File.write(output, "")
      exit = run_faked(passed: false,
        env: {"BUILDKITE" => "true", "BUILDKITE_SOURCE" => source, "BUILDKITE_PULL_REQUEST" => pr, "DUEL_OUTPUT" => output}.merge(env))
      [exit, @out.string.lines.grep(/slower, but/).join]
    end
    warned = "duel: slower, but only a pull request fails (c.fail_on), so this push passes\n"

    assert_equal [3, warned], bk.call("webhook"), "a push"
    assert_equal [3, warned.sub("push", "schedule")], bk.call("schedule")
    assert_equal [3, warned.sub("push", "tag")], bk.call("webhook", env: {"BUILDKITE_TAG" => "v1.0.0"}), "a tag's build is no push"
    assert_equal [1, ""], bk.call("webhook", pr: "42"), "a pull request"
    assert_equal [0, "duel: slower, but accepted with the duel: accept label\n"],
      bk.call("webhook", pr: "42", env: {"BUILDKITE_PULL_REQUEST_LABELS" => "bug,duel: accept"}), "accepted, by its labels"
  end

  # A push that couldn't compare fails either way, and its commit gets a
  # comment only where a regression in a push passes.
  def test_a_push_that_couldnt_compare
    repo = git_repo
    output = File.join(tmpdir, "output")
    env = {"GITHUB_OUTPUT" => output, "GITHUB_EVENT_NAME" => "push"}

    assert_equal 2, Dir.chdir(repo) { cli("--base", "nope", "--force", env: env).run }
    assert_equal "comment=none\nstatus=failed\n", File.read(output)
    File.write(output, "")

    File.write(File.join(repo, ".duel.rb"), "Duel.configure { |c| c.fail_on = :pull_requests }\n")

    assert_equal 2, Dir.chdir(repo) { cli("--base", "nope", "--force", env: env).run }
    assert_equal "comment=post\nstatus=failed\n", File.read(output)
  end

  # Nothing to compare is neutral, and couldn't compare failed, as
  # c.comment says, or by default where .duel.rb didn't load.
  def test_the_step_outputs_without_a_comparison
    repo = git_repo
    output = File.join(tmpdir, "output")
    env = {"GITHUB_OUTPUT" => output}
    Dir.chdir(repo) { cli("--base", "last-release", "--json", json, env: env).run }

    assert_equal ["comment=change\nstatus=neutral\n", "nothing_to_compare"], [File.read(output), written.fetch("status")]
    File.write(File.join(repo, ".duel.rb"), "Duel.configure { |c| c.comment = :results }\n")
    File.write(output, "")
    Dir.chdir(repo) { cli("--base", "nope", "--force", "--json", json, env: env).run }

    assert_equal ["comment=post\nstatus=failed\n", "error"], [File.read(output), written.fetch("status")]
    File.write(File.join(repo, ".duel.rb"), "Duel.configure { |c| c.comment = :always }\n")
    File.write(output, "")
    Dir.chdir(repo) { cli("--base", "last-release", env: env).run }

    assert_equal "comment=post\nstatus=neutral\n", File.read(output)
    File.write(File.join(repo, ".duel.rb"), "Duel.configure { |c| c.comment = :sometimes }\n")
    File.write(output, "")

    assert_equal 2, Dir.chdir(repo) { cli("--base", "last-release", env: env).run }
    assert_equal "duel: c.comment = :sometimes: give :always, :results, :changes, :failures, :improvements, :never\n", @err.string
    assert_equal "comment=post\nstatus=failed\n", File.read(output), "failed, on failures"
  end

  # The baseline: a directory, or its commit, and what named it.
  def test_the_baseline_described
    repo = git_repo
    first = short(repo)
    @git.call("tag", "v1")
    @git.call("commit", "-q", "--allow-empty", "-m", "two")
    config = Duel::Config.new(repo)
    config.main_branch = "main"
    described = lambda do |base, base_dir: nil|
      s = settings(base: base, base_dir: base_dir)
      cli.send(:described_baseline, config, s, Duel::Baseline.new(config, s))
    end

    assert_equal "`#{tmpdir}`", described.call(nil, base_dir: tmpdir)
    assert_equal "#{short(repo)} (where HEAD left `main`)", described.call(nil), "bare, so GitHub links it"
    gone = settings(target: "origin/gone", target_commit: first)

    assert_equal "#{first} (where HEAD left `origin/gone`, since deleted)",
      cli.send(:described_baseline, config, gone, Duel::Baseline.new(config, gone))
    assert_equal "#{first} (the last release, `v1`)", described.call("last-release")
    second = short(repo)
    config.accept_label = "duel: accept"
    s = settings(base: "last-release", accepted: IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp)

    assert_equal "#{second} (the last change accepted with the `duel: accept` label, since the last release, `v1`)",
      cli.send(:described_baseline, config, s, Duel::Baseline.new(config, s))
    config.accept_label = nil

    assert_equal "#{first} (`HEAD^`)", described.call("HEAD^")
    sha = IO.popen(["git", "-C", repo, "rev-parse", "HEAD^"], &:read).chomp

    assert_equal "#{first} (from --base)", described.call(sha), "a commit, by its hash"
    assert_equal "#{first} (from --base)", described.call(sha[0, 9]), "or part of it"
  end

  # On GitHub Actions, a push's baseline (DUEL_BASE) is the commit before
  # it, or where c.push_base says, the last commit Duel passed.
  # A file of a GitHub Actions event: a push's (the commit +before+ it),
  # or a merge queue's (its +base+).
  def event(before: nil, base: nil)
    File.join(tmpdir, "event-#{before || base}.json").tap do |path|
      File.write(path, JSON.generate(before ? {"before" => before} : {"merge_group" => {"base_sha" => base}}))
    end
  end

  def test_the_baseline_of_a_push
    repo = git_repo
    first = short(repo)
    sha = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp
    @git.call("commit", "-q", "--allow-empty", "-m", "two")
    config = Duel::Config.new(repo)
    described = lambda do |env, *argv|
      s = Dir.chdir(repo) { cli(*argv, env: env).parse }
      cli(env: env).send(:described_baseline, config, s, Duel::Baseline.new(config, s))
    end
    push = {"GITHUB_EVENT_NAME" => "push", "GITHUB_EVENT_PATH" => event(before: sha), "GITHUB_REF_NAME" => "main"}

    assert_equal "#{first} (the commit before the push)", described.call(push)
    assert_equal "#{first} (from --base)", described.call(push.merge("GITHUB_EVENT_NAME" => "pull_request"), "--base", sha), "not a push"
    assert_equal "#{first} (from --base)", described.call(push.merge("DUEL_BASE" => sha[0, 9])), "DUEL_BASE, not the event's"
    assert_equal "#{first} (from --base)", described.call(push.except("GITHUB_EVENT_NAME"), "--base", sha), "no event"
    assert_equal "#{first} (`HEAD^`)", described.call(push.slice("GITHUB_EVENT_NAME"), "--base", "HEAD^"), "a ref, named"
    @git.call("update-ref", "refs/remotes/origin/duel/passed/main", sha)

    assert_equal "#{first} (the commit before the push)", described.call(push), "by default, not the last passed"
    config.push_base = :last_passed

    assert_equal "#{first} (the last commit Duel passed)", described.call(push.merge("GITHUB_EVENT_PATH" => event(before: short(repo, "HEAD"))))
  end

  # duel base: the commit a run compares with, as a run finds it (the
  # push's, here the last commit Duel passed), or nothing where there's
  # none, or it's a directory.
  def test_duel_base
    repo = git_repo
    sha = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp
    @git.call("commit", "-q", "--allow-empty", "-m", "two")
    head = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp
    File.write(File.join(repo, ".duel.rb"), "Duel.configure { |c| c.push_base = :last_passed }\n")
    @git.call("update-ref", "refs/remotes/origin/duel/passed/main", sha)
    based = lambda do |*argv, env: {}|
      status = Dir.chdir(repo) { cli("base", *argv, env: env).run }
      [status, @out.string]
    end
    push = {"GITHUB_EVENT_NAME" => "push", "GITHUB_EVENT_PATH" => event(before: head), "GITHUB_REF_NAME" => "main"}

    assert_equal [0, "#{sha}\n"], based.call(env: push), "the last commit Duel passed"
    assert_equal [0, "#{head}\n"], based.call("--base", "HEAD")
    @git.call("update-ref", "refs/remotes/origin/duel/passed.zjit/main", head)

    assert_equal [0, "#{head}\n"], based.call("--runtime", "zjit", env: push), "that it passed on the runtime"
    assert_equal [0, "\n"], based.call("--base", "last-release"), "no release yet"
    assert_equal [0, "\n"], based.call("--base", tmpdir), "a directory"
    assert_equal [0, "duel #{Duel::VERSION}\n"], based.call("--version")
    assert_equal 2, based.call("--base", "nope").first
    assert_equal "duel base: nope isn't a commit here\n", @err.string
    assert_equal 2, based.call("--limit", "x").first
    assert_equal "duel base: invalid argument: --limit x\n", @err.string
    File.delete(File.join(repo, ".duel.rb"))

    assert_equal [0, "#{head}\n"], based.call(env: push), "the commit before the push, by default, with no .duel.rb"
  end

  # On GitHub Actions, a merge queue's baseline is its base, as its event
  # says.
  def test_the_baseline_of_a_merge_queue
    repo = git_repo
    first = short(repo)
    sha = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp
    @git.call("commit", "-q", "--allow-empty", "-m", "two")
    config = Duel::Config.new(repo)
    described = lambda do |env, *argv|
      s = Dir.chdir(repo) { cli(*argv, env: env).parse }
      cli(env: env).send(:described_baseline, config, s, Duel::Baseline.new(config, s))
    end
    queue = {"GITHUB_EVENT_NAME" => "merge_group", "GITHUB_EVENT_PATH" => event(base: sha)}

    assert_equal "#{first} (the merge queue's base)", described.call(queue)
    assert_equal "#{first} (the merge queue's base)", described.call(queue.merge("DUEL_BASE" => sha)), "DUEL_BASE that's the event's"
    assert_equal "#{first} (from --base)", described.call(queue.merge("GITHUB_EVENT_NAME" => "pull_request"), "--base", sha), "not a merge queue"
    assert_equal "#{first} (from --base)", described.call(queue, "--base", sha[0, 9]), "--base, not the event's"
  end

  # A push whose commit before it isn't here (a branch's first push, or
  # one that rewrote history) has nothing to compare, and isn't marked
  # passed.
  def test_a_push_with_no_commit_before_it
    repo = git_repo
    output = File.join(tmpdir, "output")
    File.write(File.join(repo, ".duel.rb"), "Duel.configure { |c| c.push_base = :last_passed }\n")
    env = {"GITHUB_OUTPUT" => output, "GITHUB_EVENT_NAME" => "push", "GITHUB_EVENT_PATH" => event(before: "0" * 40), "GITHUB_REF_NAME" => "main"}

    assert_equal 0, Dir.chdir(repo) { cli("--markdown", markdown, env: env).run }
    assert_equal "duel: no commit before this push to compare against\n", @out.string
    assert_includes File.read(markdown), "no commit to compare against"
    assert_equal "comment=none\nstatus=neutral\n", File.read(output)
  end

  # Where c.push_base says to compare a push with the last commit Duel
  # passed, a push that passed, or had nothing to compare, is marked
  # passed (the step output "passed", the branch that marks it). Nothing
  # else is.
  def test_marking_a_push_passed
    repo = git_repo
    sha = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp
    output = File.join(tmpdir, "output")
    outputs = lambda do |*argv, passed: true, env: {}|
      File.write(output, "")
      runner = Object.new
      runner.define_singleton_method(:run) { [] }
      runner.define_singleton_method(:passed?) { |_| passed }
      runner.define_singleton_method(:faster?) { |_| false }
      runner.define_singleton_method(:errors?) { |_| false }
      stub(Duel::Runner, :new, ->(*) { runner }) do
        pushed = {"GITHUB_OUTPUT" => output, "GITHUB_EVENT_NAME" => "push", "GITHUB_EVENT_PATH" => event(before: sha), "GITHUB_REF_NAME" => "main"}
        Dir.chdir(repo) { cli(*argv, env: pushed.merge(env)).run }
      end
      File.read(output)
    end

    assert_equal "comment=none\nstatus=neutral\n", outputs.call, "by default"
    File.write(File.join(repo, ".duel.rb"), "Duel.configure { |c| c.push_base = :last_passed }\n")
    @git.call("add", "-A")
    @git.call("commit", "-qm", "two")

    assert_equal "comment=none\nstatus=passed\npassed=duel/passed/main\n", outputs.call, "the branch that marks it"
    assert_equal "comment=none\nstatus=failed\n", outputs.call(passed: false)
    File.write(File.join(repo, ".duel.rb"), %(Duel.configure { |c| c.push_base = :last_passed\n c.accept_label = "ok" }\n))
    @git.call("commit", "-qam", "three")

    assert_equal "comment=none\nstatus=failed\nregression=accepted\npassed=duel/passed/main\n", outputs.call(passed: false, env: {"DUEL_LABELS" => %(["ok"])}),
      "accepted: marked passed"
    assert_equal "comment=none\nstatus=neutral\npassed=duel/passed/main\n", outputs.call(env: {"GITHUB_EVENT_PATH" => event(before: short(repo, "HEAD"))}),
      "nothing to compare"
    assert_equal "comment=change\nstatus=passed\n", outputs.call("--base", sha, env: {"GITHUB_EVENT_NAME" => "pull_request"}), "not a push"
  end

  # The baseline, for JSON: a directory, or the ref that named it and its
  # commit.
  def test_the_baseline_for_json
    repo = git_repo
    first = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp
    @git.call("tag", "v1")
    @git.call("commit", "-q", "--allow-empty", "-m", "two")
    config = Duel::Config.new(repo)
    config.main_branch = "main"
    described = lambda do |base, base_dir: nil|
      s = settings(base: base, base_dir: base_dir)
      cli.send(:baseline_json, config, s, Duel::Baseline.new(config, s), "base/../root")
    end
    root = File.expand_path("root")
    head = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp

    assert_equal({"ref" => nil, "commit" => nil, "root" => root}, described.call(nil, base_dir: tmpdir))
    assert_equal({"ref" => "main", "commit" => head, "root" => root}, described.call(nil))
    gone = settings(target: "origin/gone", target_commit: first)

    assert_equal({"ref" => "origin/gone", "commit" => first, "root" => root},
      cli.send(:baseline_json, config, gone, Duel::Baseline.new(config, gone), "base/../root"), "a branch since deleted")
    assert_equal({"ref" => "v1", "commit" => first, "root" => root}, described.call("last-release"))
    assert_equal({"ref" => "HEAD^", "commit" => first, "root" => root}, described.call("HEAD^"))
    @git.call("update-ref", "refs/remotes/origin/duel/passed/main", first)
    config.push_base = :last_passed
    s = settings(base: head, pushed: "main")

    assert_equal({"ref" => "origin/duel/passed/main", "commit" => first, "root" => root},
      cli.send(:baseline_json, config, s, Duel::Baseline.new(config, s), "base/../root"), "the last commit Duel passed")
  end

  # The candidate, for JSON: its commit, whether what's watched changed
  # since, and its tree.
  def test_the_candidate_for_json
    repo = git_repo
    config = Duel::Config.new(repo)
    described = lambda do |**overrides|
      given = settings(**overrides)
      cli.send(:candidate_json, config, given, Duel::Baseline.new(config, given))
    end

    File.write(File.join(repo, "notes.txt"), "x")
    @git.call("add", "notes.txt")
    @git.call("commit", "-qm", "notes")
    head = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp

    assert_equal({"commit" => head, "uncommitted_changes" => false, "root" => repo}, described.call)
    File.write(File.join(repo, "notes.txt"), "y")

    assert_equal({"commit" => head, "uncommitted_changes" => false, "root" => repo}, described.call, "only what's watched")
    File.write(File.join(repo, "duel", "a_duel.rb"), "x")

    assert_equal({"commit" => head, "uncommitted_changes" => true, "root" => repo}, described.call, "the benchmarks too")
    @git.call("checkout", "-q", "--", "duel")
    File.write(File.join(repo, "lib", "a.rb"), "x")
    @git.call("add", "-A")

    assert_equal({"commit" => head, "uncommitted_changes" => true, "root" => repo}, described.call, "staged too")
    other = FileUtils.mkdir_p(File.join(tmpdir, "other")).first

    assert_equal({"commit" => nil, "uncommitted_changes" => nil, "root" => File.join(Dir.chdir(tmpdir) { Dir.pwd }, "other")},
      Dir.chdir(other) { described.call(candidate_dir: ".") }, "resolved")
  end

  # The candidate: its commit, and whether what's watched changed since,
  # or its directory, outside a repository.
  def test_the_candidate_described
    repo = git_repo
    config = Duel::Config.new(repo)
    described = lambda do |**overrides|
      given = settings(**overrides)
      cli.send(:described_candidate, config, given, Duel::Baseline.new(config, given))
    end

    assert_equal short(repo), described.call, "bare, so GitHub links it"
    File.write(File.join(repo, "notes.txt"), "x")
    @git.call("add", "notes.txt")
    @git.call("commit", "-qm", "notes")
    File.write(File.join(repo, "notes.txt"), "y")

    assert_equal short(repo), described.call, "only what's watched"
    File.write(File.join(repo, "duel", "a_duel.rb"), "x")

    assert_equal "#{short(repo)} (with changes not committed)", described.call, "the benchmarks too"
    @git.call("checkout", "-q", "--", "duel")
    File.write(File.join(repo, "lib", "a.rb"), "x")
    @git.call("add", "-A")

    assert_equal "#{short(repo)} (with changes not committed)", described.call, "staged too"
    other = FileUtils.mkdir_p(File.join(tmpdir, "other")).first

    assert_equal "`#{other}`", described.call(candidate_dir: other)
  end

  # A pull request's run on GitHub Actions checks out a commit that merges
  # it, which isn't in the pull request, so its head is named, as merged.
  def test_the_candidate_described_as_a_pull_requests_head
    repo = git_repo
    config = Duel::Config.new(repo)
    base = short(repo)
    @git.call("checkout", "-qb", "topic")
    @git.call("commit", "-q", "--allow-empty", "-m", "topic")
    head = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp
    @git.call("checkout", "-q", "--detach", base)
    @git.call("merge", "-q", "--no-ff", "-m", "merge", "topic")
    event = File.join(tmpdir, "event.json")
    described = lambda do |pull, name: "pull_request"|
      File.write(event, JSON.generate(pull))
      cli(env: {"GITHUB_EVENT_NAME" => name, "GITHUB_EVENT_PATH" => event}).send(:described_candidate, config, settings, Duel::Baseline.new(config, settings))
    end
    pull = {"pull_request" => {"head" => {"sha" => head}, "base" => {"ref" => "main"}}}

    assert_equal "#{head[0, short(repo).size]} (merged with `main`)", described.call(pull)
    assert_equal short(repo), described.call(pull, name: "push"), "not a pull request's run"
    assert_equal short(repo), described.call({"pull_request" => {"head" => {"sha" => base}, "base" => {"ref" => "main"}}}),
      "not the commit merged"
    assert_equal short(repo), described.call({"pull_request" => {"head" => {"sha" => head}}}), "no branch"
    assert_equal short(repo), described.call({"pull_request" => {"base" => {"ref" => "main"}}}), "no head"
    assert_equal short(repo), described.call({"pull_request" => {"head" => {"sha" => head}, "base" => {"ref" => 1}}})
    assert_equal short(repo), described.call({})
    assert_equal short(repo), described.call({"pull_request" => []})
    assert_equal short(repo), described.call([])
    File.write(event, "{")

    assert_equal short(repo), cli(env: {"GITHUB_EVENT_NAME" => "pull_request", "GITHUB_EVENT_PATH" => event}).send(:described_candidate, config, settings, Duel::Baseline.new(config, settings))
    assert_equal short(repo), cli(env: {"GITHUB_EVENT_NAME" => "pull_request", "GITHUB_EVENT_PATH" => tmpdir}).send(:described_candidate, config, settings, Duel::Baseline.new(config, settings))
    assert_equal short(repo), cli(env: {"GITHUB_EVENT_NAME" => "pull_request"}).send(:described_candidate, config, settings, Duel::Baseline.new(config, settings))
    @git.call("checkout", "-q", "topic")

    assert_equal short(repo), described.call(pull), "not a merge"
  end

  # So does a GitLab merge request's merged results pipeline.
  def test_the_candidate_described_as_a_merge_requests_head
    repo = git_repo
    config = Duel::Config.new(repo)
    base = short(repo)
    @git.call("checkout", "-qb", "topic")
    @git.call("commit", "-q", "--allow-empty", "-m", "topic")
    head = IO.popen(["git", "-C", repo, "rev-parse", "HEAD"], &:read).chomp
    @git.call("checkout", "-q", "--detach", base)
    @git.call("merge", "-q", "--no-ff", "-m", "merge", "topic")
    merged = {"GITLAB_CI" => "true", "CI_PIPELINE_SOURCE" => "merge_request_event", "CI_MERGE_REQUEST_SOURCE_BRANCH_SHA" => head,
              "CI_MERGE_REQUEST_TARGET_BRANCH_NAME" => "main"}
    described = ->(env) { cli(env: env).send(:described_candidate, config, settings, Duel::Baseline.new(config, settings)) }

    assert_equal "#{head[0, base.size]} (merged with `main`)", described.call(merged)
    assert_equal short(repo), described.call(merged.except("CI_MERGE_REQUEST_SOURCE_BRANCH_SHA")), "not merged results"
    assert_equal short(repo), described.call(merged.except("CI_MERGE_REQUEST_TARGET_BRANCH_NAME")), "no branch"
    assert_equal short(repo), described.call(merged.except("GITLAB_CI")), "not GitLab's"
    assert_equal short(repo), described.call(merged.merge("CI_MERGE_REQUEST_SOURCE_BRANCH_SHA" => base)), "not the commit merged"
  end

  # A comparison with a commit: the Summary's given both described.
  def test_a_comparison_with_a_commit
    repo = git_repo
    first = short(repo)
    @git.call("commit", "-q", "--allow-empty", "-m", "two")
    runner = Object.new
    runner.define_singleton_method(:run) { [] }
    runner.define_singleton_method(:passed?) { |_| true }
    runner.define_singleton_method(:faster?) { |_| false }
    made = Object.new
    made.define_singleton_method(:markdown) { "MARKDOWN\n" }
    made.define_singleton_method(:to_h) { {} }
    summarized = []
    reported = []
    status = stub(Duel::Runner, :new, ->(*) { runner }) do
      stub(Duel::Summary, :new, ->(*, **options) { (summarized << options) && made }) do
        stub(Duel::JSONReport, :new, ->(*, **options) { (reported << options) && made }) do
          Dir.chdir(repo) { cli("--base", "HEAD^", "--force", "--markdown", markdown, "--json", json).run }
        end
      end
    end

    assert_equal 0, status
    assert_equal ["#{first} (`HEAD^`)", short(repo)], summarized.first.values_at(:baseline, :candidate)
    sha = ->(ref) { IO.popen(["git", "-C", repo, "rev-parse", ref], &:read).chomp }

    assert_equal [{"ref" => "HEAD^", "commit" => sha.call("HEAD^")}, sha.call("HEAD")],
      [reported.first.fetch(:baseline).slice("ref", "commit"), reported.first.fetch(:candidate).fetch("commit")]
  ensure
    Dir.chdir(repo) { Duel::Baseline.new(Duel::Config.new(repo), settings).clean } if repo
  end

  def test_init
    made = []
    init = Object.new
    init.define_singleton_method(:run) { 7 }
    status = stub(Duel::Init, :new, ->(*args, **options) { (made << [*args, options]) && init }) { cli("init", "--force").run }

    assert_equal [7, [["--force"], {out: @out, err: @err}]], [status, made.first]
  end
end
