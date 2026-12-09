# frozen_string_literal: true

require_relative "test_helper"

# `duel rank` (Duel::Command::Rank), run as `duel` runs it.
class CommandTest < PluginTest
  cover "Duel::Command::Rank*"

  def cli(*argv, env: {}) = Duel::CLI.new(argv, env: env, out: (@out = StringIO.new), err: (@err = StringIO.new))

  # A .duel.rb that uses the plugin.
  USED = "Duel.configure { |c| c.use :rank }\n"

  # `duel rank`, in a project of its own (whatever the run's event says
  # of a baseline), with its workers faked, and its reports.
  def rank_with(workers, *argv, env: {}, config: USED)
    project = FileUtils.mkdir_p(File.join(tmpdir, "ranked")).first
    File.write(File.join(project, ".duel.rb"), config)
    event = File.join(tmpdir, "event.json")
    File.write(event, JSON.generate({"before" => "abc"}))
    env = {"GITHUB_EVENT_NAME" => "push", "GITHUB_EVENT_PATH" => event, **env}
    made = []
    ranking = Duel::Rank::Ranking.method(:new)
    status = stub(Duel::Rank::Ranking, :new, ->(*args, **options) { ranking.call(*args, **options).tap { |r| made << r } }) do
      Dir.chdir(project) { cli("rank", "--processes", "3", "--jobs", "1", *argv, env:).run }
    end
    [status, made.first]
  end

  def rank_pair(workers, name = "r: x before y")
    rank = {"name" => "r", "earlier" => "x", "later" => "y", "limit" => nil, "cpu" => "thread"}
    workers.benchmark(name, judge: %w[timed], meta: {"rank" => rank}) { |_, n, _| {"timed" => {"cpu" => n * 100_000}, "counted" => {}, "heap" => 0} }
  end

  def test_rank
    json = File.join(tmpdir, "reports", "rank.json")
    markdown = File.join(tmpdir, "reports", "rank.md")
    with_fake_workers do |workers|
      rank_pair(workers)
      outputs = File.join(tmpdir, "outputs")
      status, ranking = rank_with(workers, "--json", json, "--markdown", markdown, env: {"GITHUB_OUTPUT" => outputs})
      settings = ranking.instance_variable_get(:@settings)

      assert_equal 0, status
      assert_equal [nil, nil, false], [settings.base, settings.base_dir, settings.force]
      assert_equal File.realpath(File.join(tmpdir, "ranked", ".duel.rb")), File.realpath(settings.config_path), "the project's"
      assert_match(/\ARanking 1 pair, 1 at a time, in /, @out.string)
      assert_equal ["rank", "passed", 0], JSON.parse(File.read(json)).values_at("kind", "status", "exit")
      assert_equal "### 🟢 Duel: no pair out of order\n", File.read(markdown).lines.first
      refute_path_exists outputs, "a rank comments on nothing"
      workers.fail("head-1", "setup", "r: x before y")
      status, = rank_with(workers, "--json", json, env: {"GITHUB_OUTPUT" => outputs})

      assert_equal 1, status
      assert_equal ["failed", 1, "error"], JSON.parse(File.read(json)).then { |report| [*report.values_at("status", "exit"), report.fetch("pairs").first.fetch("verdict")] }
      refute_path_exists outputs
    end
  end

  # Nothing to rank passes, saying so.
  # `duel rank` ranks the ranks of a project whose .duel.rb uses the
  # plugin: elsewhere its workers would have no duel_rank, and it says
  # what to add.
  def test_rank_without_the_plugin
    with_fake_workers do |workers|
      rank_pair(workers)

      assert_equal 2, rank_with(workers, config: "").first
      assert_equal "duel: .duel.rb doesn't use duel-rank, whose ranks `duel rank` ranks: add c.use :rank\n", @err.string
    end
  end

  # `duel rank --help` says what it does, and takes duel's options.
  def test_help
    help = cli.send(:parser, Duel::Settings.defaults)
    rank = Duel::Command::Rank.new([], out: StringIO.new, err: StringIO.new).send(:parser, Duel::Settings.defaults)

    assert_equal "Usage: duel rank [options]\n\nFails if a later entry of a rank (duel_rank) is faster than an earlier one, in this tree " \
      "(--candidate's, or\nthis one). Its options are duel's, but --base and --force: it ranks one tree.\n\n", rank.banner
    assert_equal help.help.delete_prefix(Duel::CLI::USAGE), rank.help.delete_prefix(rank.banner)
  end

  def test_nothing_to_rank
    json = File.join(tmpdir, "rank.json")
    with_fake_workers do |workers|
      markdown = File.join(tmpdir, "rank.md")

      assert_equal 0, rank_with(workers, "--json", json, "--markdown", markdown).first
      assert_equal "duel: no rank (duel_rank) has a pair to rank\n", @out.string.lines.last
      assert_equal "### ⬜ Duel: nothing to rank\n", File.read(markdown).lines.first
      assert_equal %w[rank nothing_to_compare], JSON.parse(File.read(json)).values_at("kind", "status")
      rank_pair(workers)

      assert_equal 0, rank_with(workers, "--filter", "nope").first
      assert_equal "duel: no rank (duel_rank) has a pair to rank that matches --filter\n", @out.string.lines.last
    end
  end

  # A rank whose skip: left one entry has no pair, and the reports say
  # what it left out, and why.
  def test_nothing_to_rank_but_what_was_left_out
    json = File.join(tmpdir, "rank.json")
    markdown = File.join(tmpdir, "rank.md")
    with_fake_workers do |workers|
      workers.records = {"ranks" => {"r" => {"order" => %w[x y z], "left_out" => {"y" => "it doesn't load here", "z" => "no"}}}}

      assert_equal 0, rank_with(workers, "--json", json, "--markdown", markdown).first
      assert_includes @out.string, "  r leaves y out: it doesn't load here\n"
      assert_equal "### ⬜ Duel: nothing to rank\n\nno rank (duel\\_rank) has a pair to rank\n" \
        "\n- `r` leaves `y` out: it doesn't load here\n- `r` leaves `z` out: no\n", File.read(markdown)
      assert_equal [0, "duel: no rank (duel_rank) has a pair to rank",
        [{"rank" => "r", "entry" => "y", "reason" => "it doesn't load here"}, {"rank" => "r", "entry" => "z", "reason" => "no"}]],
        JSON.parse(File.read(json)).values_at("exit", "message", "left_out")
      workers.records = {}

      assert_equal 0, rank_with(workers, "--markdown", markdown).first
      assert_equal "### ⬜ Duel: nothing to rank\n\nno rank (duel\\_rank) has a pair to rank\n", File.read(markdown), "no list"
    end
  end

  # A baseline, or --force, is duel's, not duel rank's, which ranks one
  # tree: one given as an option is a mistake. The environment's
  # (DUEL_BASE, DUEL_FORCE) are left out: a job that runs duel too may
  # set them.
  def test_rank_takes_no_baseline
    [%w[--base main], %W[--base #{tmpdir}], %w[--force], %w[--base main --force]].each do |argv|
      assert_equal 2, cli("rank", *argv).run
      assert_equal "duel: invalid option: #{argv.grep(/\A--/).join(", ")} (duel rank ranks one tree: --candidate's, or this one)\n", @err.string
    end
    {"--base" => [{"DUEL_BASE" => tmpdir}, "--base", "v1"], "--force" => [{"DUEL_BASE" => "v1"}, "--force"]}.each do |said, (env, *argv)|
      assert_equal 2, cli("rank", *argv, env:).run
      assert_equal "duel: invalid option: #{said} (duel rank ranks one tree: --candidate's, or this one)\n", @err.string, said
    end
    assert_equal 2, cli("rank", "base").run
    assert_equal "duel: needless argument: base\n", @err.string, "duel's own commands are none of duel rank's"
    assert_equal 0, cli("rank", "--version").run
    assert_equal "duel #{Duel::VERSION}\n", @out.string
  end

  # A baseline, or --force, that the environment sets (DUEL_BASE,
  # DUEL_FORCE) is left out of a rank, unchecked: a job that runs duel
  # too may set them, and one that duel would refuse is none of the
  # rank's.
  def test_rank_leaves_out_the_environments_baseline
    with_fake_workers do |workers|
      rank_pair(workers)
      [{"DUEL_BASE" => "main"}, {"DUEL_BASE" => tmpdir}, {"DUEL_FORCE" => "1"}, {"DUEL_BASE" => "v1", "DUEL_FORCE" => "true"},
        {"DUEL_FORCE" => "yes"}].each do |env|
        status, ranking = rank_with(workers, env:)
        settings = ranking.instance_variable_get(:@settings)

        assert_equal [0, nil, nil, false], [status, settings.base, settings.base_dir, settings.force], env.inspect
      end
    end
  end

  # A rank builds its tree first (c.build), as duel builds the candidate,
  # and one that won't build is a rank that couldn't run.
  def test_rank_builds_the_tree
    with_fake_workers do |workers|
      rank_pair(workers)
      # (Ruby builds it, not a shell's commands: cmd.exe takes ; for text.)
      builds = %(#{RbConfig.ruby} -e "File.write('built', '')")

      assert_equal 0, rank_with(workers, config: "#{USED}Duel.configure { |c| c.build = #{builds.inspect} }\n").first
      assert_path_exists File.join(tmpdir, "ranked", "built")
      candidate = FileUtils.mkdir_p(File.join(tmpdir, "candidate")).first

      assert_equal 0, rank_with(workers, "--candidate", candidate, config: "#{USED}Duel.configure { |c| c.build = #{builds.inspect} }\n").first
      assert_path_exists File.join(candidate, "built"), "--candidate's"
      failing = %(#{RbConfig.ruby} -e "puts 'nope'; exit 1")

      assert_equal 2, rank_with(workers, config: "#{USED}Duel.configure { |c| c.build = #{failing.inspect} }\n").first
      assert_equal "duel: building the tree (#{failing}) failed:\nnope\n", @err.string
    end
  end

  # A ranking that couldn't run says so, and its JSON is a rank's.
  def test_a_rank_that_couldnt_run
    json = File.join(tmpdir, "rank.json")
    markdown = File.join(tmpdir, "rank.md")
    outputs = File.join(tmpdir, "outputs")
    status = stub(Duel::Lock, :hold, ->(_) { raise Duel::Error, "another duel run (pid 1) is using it" }) do
      Dir.chdir(tmpdir) { cli("rank", "--json", json, "--markdown", markdown, env: {"GITHUB_OUTPUT" => outputs}).run }
    end

    refute_path_exists outputs, "a rank comments on nothing"

    assert_equal [2, "duel: another duel run (pid 1) is using it\n"], [status, @err.string]
    assert_equal "### 🔻 Duel: couldn't rank\n", File.read(markdown).lines.first
    assert_equal ["rank", "error", 2, "duel: another duel run (pid 1) is using it"], JSON.parse(File.read(json)).values_at("kind", "status", "exit", "message")
  end
end
