# frozen_string_literal: true

require "erb"
require "open3"
require "pathname"
require "rails/generators"
require "duel/version" # (the templates install exactly this release)

module Duel
  module Generators
    # `rails generate duel:install`: sets Duel up for the app, with
    # .duel.rb, the benchmark environment, benchmarks of its requests and
    # of its boot, and a GitHub Actions workflow, and adds StackProf (and
    # the plugin for its database's server) to the Gemfile. An app in a
    # subdirectory of its repository (a monorepo's) gets a workflow at the
    # repository's root, run in the app's directory.
    class InstallGenerator < ::Rails::Generators::Base
      source_root File.join(File.dirname(__FILE__), "templates")

      desc "Sets Duel up for this app: .duel.rb, config/environments/benchmark.rb, " \
        "benchmarks of its requests (duel/requests_duel.rb) and its boot (duel/boot_duel.rb), and a GitHub Actions workflow."

      class_option :database, type: :string, enum: %w[sqlite postgresql mysql2 trilogy],
        desc: "Each worker's database (default: as the app's own)"
      class_option :badge, type: :boolean, default: false,
        desc: "Write a job that keeps a badge for the README (it needs contents: write)"
      class_option :check, type: :boolean, default: false,
        desc: "Say how the workflows differ from what it writes (with the same options), and write nothing"

      # The adapters each worker's database can stand in for, by the
      # database duel-rails calls it.
      ADAPTERS = {"sqlite3" => "sqlite", "postgresql" => "postgresql", "postgis" => "postgresql",
                  "mysql2" => "mysql2", "trilogy" => "trilogy"}.freeze

      # The plugin each database's server comes from.
      PLUGINS = {"postgresql" => "duel-postgresql", "mysql2" => "duel-mysql", "trilogy" => "duel-mysql"}.freeze

      # The most requests benchmarked at first.
      ROUTES = 10

      # Controllers of Rails's own (its health check, Active Storage...).
      FRAMEWORK = %r{\A(rails|active_storage|action_mailbox|turbo)/}

      def create_config = (template("duel.rb.tt", ".duel.rb") unless checking?)

      def create_environment = (template("benchmark.rb.tt", "config/environments/benchmark.rb") unless checking?)

      def create_benchmarks = (template("requests_duel.rb.tt", "duel/requests_duel.rb") unless checking?)

      def create_boot_benchmark = (template("boot_duel.rb.tt", "duel/boot_duel.rb") unless checking?)

      # The workflows, at the repository's root (see #workflows).
      def create_workflow
        workflows.each { |source, path| template(source, path) } unless checking?
      end

      # The plugin that gives each worker its database's server.
      def add_plugin
        return if checking?

        plugin = PLUGINS[database]
        gem(plugin, group: :development) if plugin && !gemfile.include?(plugin)
      end

      # StackProf, for profiles of regressions: it runs on CRuby only, so
      # it's left out of JRuby's and TruffleRuby's bundles.
      def add_stackprof
        gem("stackprof", platforms: :mri, group: :development) unless checking? || gemfile.include?("stackprof")
      end

      # With --check, says whether each workflow is what it writes, or how
      # it differs (as diff -u has it), or that it's missing, as `duel init
      # --check` does, and exits with 1 where one isn't (a generator's
      # failure doesn't change its exit status otherwise).
      def check_workflows
        return unless checking?

        differ = workflows.count { |source, path| !same?(source, path) }
        exit(1) if differ.positive?
      end

      private

      def checking? = options.fetch(:check)

      # The workflows' templates, by where they're written: perf.yml, and
      # perf-comment.yml, which comments on a pull request with the
      # report, and perf-label.yml, which runs for the label that accepts a
      # regression, where there's one, or, for an app in a subdirectory,
      # perf-<its path>.yml (perf-apps-blog.yml), perf-<its path>-comment.yml
      # and perf-<its path>-label.yml, so that each of a monorepo's apps can
      # have its own.
      def workflows
        dir = working_directory
        name = dir ? "perf-#{dir.tr("/", "-")}" : "perf"
        github = File.join(repository, ".github", "workflows")
        {"perf.yml.tt" => File.join(github, "#{name}.yml"), "perf-comment.yml.tt" => File.join(github, "#{name}-comment.yml"),
         "perf-label.yml.tt" => (File.join(github, "#{name}-label.yml") if accept_label)}.compact
      end

      # Whether the workflow at +path+ is what the template +source+ makes,
      # saying so, or how it differs, or that it's missing.
      def same?(source, path)
        shown = Pathname(path).relative_path_from(destination_root).to_s
        unless File.file?(path)
          say_status :missing, shown
          return false
        end

        content = ERB.new(File.read(find_in_source_paths(source)), trim_mode: "-").result(template_binding)
        # (Open3's own, not Duel's Spawn.open3, which is Duel's alone: on
        # JRuby on Windows too, it runs diff.exe by name, given no
        # environment of its own, as it should. So does #repository, git.)
        differences, = Open3.capture2("diff", "-u", "-L", shown, "-L", "#{shown} (duel:install)", path, "-", stdin_data: content)
        say_status(differences.empty? ? :identical : :differs, shown)
        say differences unless differences.empty?
        differences.empty?
      end

      # A binding for a template, as Thor's: of the generator, and none of
      # a method's variables.
      def template_binding = binding

      # The app's settings, which decide the workflow's jobs, as for
      # `duel init` (see Duel::Init#settings): its .duel.rb's, which
      # create_config has written by now (or kept), or nil where it doesn't
      # load, and then the workflow has both jobs for pushes, and says so.
      def settings = instance_variable_defined?(:@settings) ? @settings : (@settings = load_settings)

      def load_settings
        Duel.load_config(File.join(destination_root, ".duel.rb"))
      rescue ScriptError, StandardError => e
        say_status :warning, ".duel.rb didn't load (#{e.class}: #{e}), so the workflows take Duel's defaults"
        nil
      end

      # The label that accepts a regression, for the workflows, as for
      # `duel init` (see Duel::Init#accept_label).
      def accept_label = (settings || ::Duel::Config.new).accept_label

      # The name of the workflow that runs for that label, as for
      # `duel init` (see Duel::Init#label_workflow).
      def label_workflow = "Perf label#{" (#{working_directory})" if working_directory}"

      # Whether the workflow keeps a badge for the README (--badge), as for
      # `duel init` (see Duel::Init#badge?).
      def badge? = options.fetch(:badge)

      def gemfile = File.read(File.join(destination_root, "Gemfile"))

      # The database each worker gets: as asked, or as the app's own
      # primary database is, or nil for one Duel can't give it.
      def database = options[:database] || ADAPTERS[adapter]

      # The app's primary database's adapter (nil without Active Record).
      def adapter
        return unless defined?(::ActiveRecord::Base)

        configs = ::ActiveRecord::Base.configurations.configs_for(env_name: ::Rails.env)
        (configs.find { |config| config.name == "primary" } || configs.first)&.adapter
      end

      # The app's first ROUTES routes a GET without parameters reaches, as
      # [name, request]: "posts: index", "GET /posts". Each path once, and
      # each action once (a benchmark's name is its own): the root, say,
      # that reaches what /posts does is benchmarked once.
      def routes
        found = ::Rails.application.routes.routes.filter_map do |route|
          controller, action = route.requirements.values_at(:controller, :action)
          path = route.path.spec.to_s.delete_suffix("(.:format)")
          next unless route.verb == "GET" && controller && !controller.match?(FRAMEWORK) && !path.match?(/[:*(]/)

          ["#{controller}: #{action}", "GET #{path}"]
        end
        found.uniq(&:last).uniq(&:first).first(ROUTES)
      end

      # Whether the app has fixtures (test/fixtures), for each worker's data.
      def fixtures? = Dir.glob("test/fixtures/**/*.yml", base: destination_root).any?

      # Whether the app names its Ruby in a .ruby-version: then each version
      # runs on the Ruby its own names (c.ruby = :version_file), and the
      # workflow installs the app's.
      def version_file? = File.exist?(File.join(destination_root, ".ruby-version"))

      # The Ruby the workflow runs: none, where .ruby-version says.
      def ruby_version = (RUBY_VERSION.rpartition(".").first unless version_file?)

      # The root of the app's git repository: the app's own directory,
      # outside one (or without git). Found once, as every template asks
      # (see #marker).
      def repository = @repository ||= find_repository

      def find_repository
        top, _, status = Open3.capture3("git", "-C", destination_root, "rev-parse", "--show-toplevel")
        status.success? ? top.chomp : destination_root
      rescue SystemCallError
        destination_root
      end

      # The branch the workflow guards, as pushes to it run Duel: the one
      # origin's HEAD names (the repository's default, in a clone of it),
      # or else main, or master, whichever is there, or main, as for
      # `duel init` (see Duel::Init#default_branch). Found once.
      def default_branch
        @default_branch ||= git_line("symbolic-ref", "--short", "refs/remotes/origin/HEAD")&.delete_prefix("origin/") ||
          %w[main master].find { |branch| git_line("rev-parse", "--verify", "refs/heads/#{branch}") } || "main"
      end

      # What git printed in the app's directory, its first line, or nil
      # where it printed nothing (as each of #default_branch's does where
      # it fails, saying why on stderr), or there's no git.
      def git_line(*args)
        Open3.capture3("git", "-C", destination_root, *args).first.lines.first&.chomp
      rescue SystemCallError
        nil
      end

      # The app's directory, from its repository's root ("apps/blog"), or
      # nil for an app at the root.
      def working_directory
        path = Pathname(File.realpath(destination_root)).relative_path_from(File.realpath(repository)).to_s
        path unless path == "."
      end

      # What marks the workflow's comment on a pull request, as `duel
      # init`'s does (see Duel::Init#marker).
      def marker = ["duel", working_directory].compact.join(" ")
    end
  end
end
