# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"
require "rbconfig"
require_relative "../duel"
require_relative "mark_passed"
require_relative "rubies"
require_relative "spawn"

module Duel
  # The version to compare against: a directory (Settings#base_dir), or a
  # git commit checked out (and built, see Config#build) where #checkout
  # says. Settings#base names the commit:
  #
  # - nil: where HEAD left the main branch (their merge base): for a
  #   pull request, the branch it targets (Settings#target, or where
  #   that's gone, the commit it was at: Settings#target_commit), or else
  #   Config#main_branch, or the one origin/HEAD names, or origin/main, or
  #   origin/master, or (a repository without a remote) main, or master
  # - "last-release": the newest release tag (Config#release_tags) before
  #   HEAD, to catch slowdowns too small for any one change to fail but
  #   that add up between releases, or a commit since then that merged a
  #   pull request with Config#accept_label (see #last_release)
  # - a push's (Settings#pushed, the branch pushed): the commit before it, or where
  #   Config#push_base says, the last commit Duel passed (#passed)
  # - anything else: a git ref
  # @api private
  class Baseline
    LAST_RELEASE = "last-release"
    # The main branch's usual names, origin's first (see #main_branch).
    BRANCHES = %w[origin/main origin/master main master].freeze

    def initialize(config, settings)
      @config = config
      @settings = settings
    end

    # The commit, or nil for "last-release" with no release yet, and for
    # a push with no commit before it here (see #pushed).
    def ref
      return @ref if instance_variable_defined?(:@ref)

      @ref = case @settings.base
      when nil then merge_base
      when LAST_RELEASE then last_release
      else @settings.pushed ? pushed : @settings.base
      end
    end

    # The newest release tag (Config#release_tags) before HEAD, or nil.
    def release
      return @release if instance_variable_defined?(:@release)

      matches = Config.list(@config.release_tags).flat_map { |glob| ["--match", glob] }
      @release = git("describe", "--tags", "--abbrev=0", *matches, "HEAD^", allow_failure: true)
    end

    # The last release, or where a pull request merged since then was
    # accepted with Config#accept_label, the commit that merged the last
    # one (Settings#accepted, or on GitHub Actions, #merged_accepted):
    # what it slowed down was accepted, so it's compared with instead.
    # Nil with no release.
    def last_release
      found = release or return
      accepted = @settings.accepted || merged_accepted(found)
      return found unless accepted && !@config.accept_label.nil?
      return found unless ancestor?(found, accepted) && !ancestor?(accepted, found) && ancestor?(accepted, "HEAD")

      accepted
    end

    def ancestor?(commit, of) = !git("merge-base", "--is-ancestor", commit, of, allow_failure: true).nil?

    # The last commit since +release+ that merged a pull request with
    # Config#accept_label, on GitHub (in Settings#repository: a scheduled
    # run's on GitHub Actions), as gh finds them, or nil: without the
    # label, or gh, or what gh needs (GH_TOKEN), say.
    def merged_accepted(release)
      repository = @settings.repository
      label = @config.accept_label
      return unless repository && label

      since = Time.at(Integer(git("log", "-1", "--format=%ct", release))).utc.strftime("%Y-%m-%dT%H:%M:%SZ")
      merged, _, status = Spawn.open3(:capture3, "gh", "pr", "list", "--repo", repository, "--state", "merged", "--label", label,
        "--search", "merged:>=#{since}", "--limit", "1000", "--json", "mergeCommit", "--jq", ".[].mergeCommit.oid")
      return unless status.success?

      merges = merged.split
      git("rev-list", "#{release}..HEAD").split.find { |commit| merges.include?(commit) }
    rescue SystemCallError # (no gh)
      nil
    end

    # The branch that marks the last commit Duel passed in a push to the
    # branch pushed (Settings#pushed), for Config#push_base:
    # duel/passed/main, or for a project in a subdirectory of its
    # repository, with its path (duel/passed-gems-parser/main), so each
    # branch, and each of a monorepo's projects, has its own. (As
    # Init#passed_branch names them, which the workflow is given.) And
    # each runtime (Settings#runtime) has its own, duel/passed.zjit/main,
    # as a commit that passed on one may have been slower on another.
    def passed_branch
      project = "-#{prefix.tr("/", "-")}" unless prefix.empty?
      runtime = @settings.runtime&.then { |its| ".#{its.in_branch}" }
      "duel/passed#{project}#{runtime}/#{@settings.pushed}"
    end

    # The last commit Duel passed in a push, as checked out from GitHub
    # (#passed_branch, on origin): the one that the commit there names,
    # where `duel mark-passed` marked it on GitHub (MarkPassed::MESSAGE),
    # or else that commit (on GitLab, or where it was moved by hand).
    def passed
      branch = "origin/#{passed_branch}"
      git("log", "-1", "--format=%B", branch, allow_failure: true).to_s[MarkPassed::MARKED, 1] || branch
    end

    # Whether nothing #watched changed since the baseline (only for a git
    # baseline compared with the working tree).
    def unchanged?
      return false if @settings.base_dir || @settings.candidate_dir

      # (There's a ref: CLI#run checks first.)
      commit = ref #: String
      !git("diff", "--quiet", commit, "--", *watched, allow_failure: true).nil?
    end

    # What a change must touch to be compared, from the root: the code
    # (Config#watch), and what decides how it's measured. Each version
    # runs the candidate's benchmarks and configuration, so a change to
    # only those compares the code with itself, which checks them. They
    # are the benchmarks' directory (the glob's, up to its first
    # wildcard), the configuration's file (or where there's none, each
    # place one could be), and with each version on its own Ruby, the
    # version files at the root.
    def watched
      measured = benchmarks + config_files
      measured.concat(version_files) if (@settings.ruby || @config.ruby) == :version_file
      (Config.list(@config.watch) + measured).uniq
    end

    # The baseline's tree, checked out and built if it's a commit. A
    # checkout already there is kept only as what built it says
    # (#built_by): of that commit, and where there's a build, by this
    # Ruby. One a build failed in, or that another Ruby built (whose C
    # extension the next build wouldn't redo, as nothing it's built from
    # changed), is checked out and built afresh.
    def root
      base_dir = @settings.base_dir
      return File.expand_path(base_dir) if base_dir

      sha = git("rev-parse", "#{ref}^{commit}")
      dir = checkout
      tree = within(dir)
      built = File.join(@config.state, "base.built")
      unless git("-C", dir, "rev-parse", "HEAD", allow_failure: true) == sha && File.exist?(built) && File.read(built) == built_by(sha)
        FileUtils.rm_rf(dir)
        git("worktree", "prune") # (git's record of it)
        git("worktree", "add", dir, sha)
        build(tree, "the baseline") if Dir.exist?(tree)
        FileUtils.mkdir_p(@config.state)
        File.write(built, built_by(sha))
      end
      raise Error, "the baseline (#{ref}) has no #{prefix}: compare with --base REF, a commit that has it" unless Dir.exist?(tree)

      tree
    end

    # What built the baseline's checkout of +sha+ (see #root): the commit,
    # and where there's a build, the Ruby it ran on (Duel's, whose bin
    # Bundler and rbenv put first on the PATH).
    def built_by(sha) = @config.build ? "#{sha}\n#{Baseline.ruby}" : sha

    # The Ruby running Duel: its path and what it says it is, which a new
    # patch release, or another Ruby of the same version, changes.
    def self.ruby = "#{RbConfig.ruby} #{RUBY_DESCRIPTION}"

    # Where the project is in a checkout of its repository at +dir+: as far
    # from the top as it is in its own (a project in a subdirectory of a
    # monorepo, say).
    def within(dir) = prefix.empty? ? dir : File.join(dir, prefix)

    # The project's path from its repository's top level ("" at the top,
    # and outside a repository).
    def prefix = @prefix ||= git("rev-parse", "--show-prefix", allow_failure: true).to_s.chomp("/")

    # Where a git baseline is checked out (the whole repository, whose
    # #within is the project): next to the repository's top level, under a
    # hidden name as long as its own, from the project's path's hash
    # (".3f9c2a1b7", next to duel-rails), so the two versions' paths (with
    # symlinks resolved, as Rails resolves its root) are alike: as long,
    # and as deep. What a version does with its own paths (looking for a
    # file a request might be for, say) takes longer on a longer or a
    # deeper one, and a baseline that measured slower would hide a
    # regression that small. (A repository named with one letter has a
    # name of two.) Where that can't be (a directory Duel can't write in,
    # or something else of that name there), tmp/duel/base.
    def checkout
      root = File.realpath(@config.root)
      top = root.delete_suffix("/#{prefix}")
      length = [File.basename(top).length - 1, 1].max
      sibling = File.join(File.dirname(top), ".#{Digest::SHA256.hexdigest(root).ljust(length, "0")[0, length]}")
      return sibling if File.writable?(File.dirname(top)) && (!File.exist?(sibling) || ours?(sibling))

      File.join(@config.state, "base")
    end

    # Removes what Duel keeps (Config#state: tmp/duel), and the baseline's
    # checkout (and git's record of it as a worktree).
    def clean
      FileUtils.rm_rf(@config.state)
      FileUtils.rm_rf(checkout)
      git("worktree", "prune", allow_failure: true) # (not a git repository, say)
    end

    # The main branch (see #ref).
    def main_branch
      @settings.target || @config.main_branch ||
        git("symbolic-ref", "--short", "refs/remotes/origin/HEAD", allow_failure: true) ||
        BRANCHES.find { |branch| git("rev-parse", branch, allow_failure: true) } ||
        raise(Error, "no main branch to compare with (set c.main_branch in .duel.rb, or --base)")
    end

    # The commit that the branch a pull request targets was at
    # (Settings#target_commit), where the branch is gone, or else nil.
    # Merging the pull request below it in a stack can delete one after the
    # run's event, and the pull request's merge commit still has its commit.
    # (Looked for once, so a report says what #ref compared with.)
    def deleted_target
      return @deleted_target if instance_variable_defined?(:@deleted_target)

      commit = @settings.target_commit
      @deleted_target = (commit if commit?(commit) && !commit?(@settings.target))
    end

    # Builds the tree in +dir+ (Config#build), if there's a build: the
    # baseline's when it's checked out, and the candidate's before every
    # run, so a stale or missing build (a C extension the code quietly
    # does without, say) never decides a comparison. Builds are
    # incremental, so one already done costs little.
    def build(dir, what) = Baseline.build(@config, dir, what)

    # Builds the tree in +dir+ as +config+ says (see #build), +what+ it is
    # as a failure says it ("the tree", say): a tree with no baseline too,
    # as a command that measures one tree builds it (duel-rank's `duel
    # rank`, say). A command's to build on (see CLI), though the rest of
    # Baseline is Duel's own.
    def self.build(config, dir, what)
      command = config.build
      return unless command

      output, status = Spawn.open3(:capture2e, command, chdir: dir)
      raise Error, "building #{what} (#{command}) failed:\n#{output}" unless status.success?
    end

    private

    # Each of the benchmarks' globs' directory (see #watched), or for
    # benchmarks at the root, its glob, as git matches one. Or of the files
    # that the run is given (Settings#files), each in the project.
    def benchmarks
      return @settings.files.to_a.filter_map { |path| path.delete_prefix(File.join(@config.root, "")) if path.start_with?(File.join(@config.root, "")) } if @settings.given?

      Config.list(@config.benchmarks).map do |glob|
        dir = glob.split("/").take_while { |part| !part.match?(/[*?\[{]/) }.join("/")
        dir.empty? ? ":(glob)#{glob}" : dir
      end
    end

    # The configuration's file, from the root, or where there's none, each
    # place one could be (ConfigFile::LOCATIONS): adding one is a change.
    def config_files
      path = @settings.config_path
      path ? [ConfigFile.new(path).relative_path] : ConfigFile::LOCATIONS
    end

    # The version files at the root (see Rubies).
    def version_files = Rubies::VERSION_FILES.select { |name| File.exist?(File.join(@config.root, name)) }

    # Where HEAD left the main branch: their merge base, which there isn't
    # when their histories are unrelated, or in a shallow clone (CI's,
    # fetched without the history), where git fails saying nothing.
    def merge_base
      unless git("rev-parse", "HEAD", allow_failure: true)
        raise Error, "this repository has no commits yet, so there's nothing to compare with: commit, " \
          "or compare with a directory (--base DIR)"
      end
      branch = main_branch
      out, err, status = Spawn.open3(:capture3, "git", "-C", @config.root, "merge-base", "HEAD", deleted_target || branch)
      return out.chomp if status.success?
      raise Error, "git merge-base HEAD #{branch} failed: #{err.chomp}" unless err.empty?

      why = if git("rev-parse", "--is-shallow-repository") == "true"
        "this is a shallow clone. Fetch the whole history (on GitHub Actions, fetch-depth: 0 for actions/checkout)"
      else
        "their histories are unrelated. Set c.main_branch in .duel.rb"
      end
      raise Error, "HEAD and #{branch} have no commit in common: #{why}, or compare with --base REF"
    end

    # Whether +ref+ names a commit that's here.
    def commit?(ref) = !git("cat-file", "-e", "#{ref}^{commit}", allow_failure: true).nil?

    # A push's baseline: the last commit Duel passed (#passed), where
    # Config#push_base says and HEAD has it, or else the commit before the
    # push, or nil where that isn't here (a branch's first push, or one
    # that rewrote history).
    def pushed
      return passed if @config.push_base == :last_passed && ancestor?(passed, "HEAD")

      before = @settings.base #: String
      before if commit?(before)
    end

    # Whether +dir+ is a checkout of this repository (a worktree of it).
    def ours?(dir) = common_dir(dir) == common_dir(@config.root)

    # The repository a directory is a checkout of (its git directory), or
    # nil for none.
    def common_dir(dir) = git("-C", dir, "rev-parse", "--path-format=absolute", "--git-common-dir", allow_failure: true)

    def git(*args, allow_failure: false)
      out, err, status = Spawn.open3(:capture3, "git", "-C", @config.root, *args)
      return out.chomp if status.success?
      raise Error, "git #{args.join(" ")} failed: #{err.chomp}" unless allow_failure
    end
  end
end
