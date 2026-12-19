# frozen_string_literal: true

module Duel
  # What benchmarks run on: a Ruby, the JIT it runs with, and the options
  # and environment it starts with. .duel.rb names those a project cares
  # about (Config#runtime):
  #
  #   Duel.configure do |c|
  #     c.runtime :yjit, jit: :yjit
  #     c.runtime :zjit, jit: :zjit
  #     c.runtime :jruby, ruby: "jruby-10.1.3.0"
  #     c.runtime :jruby_c1, ruby: "jruby-10.1.3.0", jit: :c1
  #   end
  #
  # `duel --runtime zjit` compares two versions of the code on one, and
  # `duel runtimes` compares one version of the code on each of them. Both
  # take one that isn't named too, as .parse reads it.
  #
  # (Workers load this file, as .duel.rb names runtimes there too, but only
  # the runner finds their Rubies, with Rubies, which it loads: that takes
  # open3, which would be loaded ahead of a version's own.)
  class Runtime
    # What a runtime's name may be: it's typed as an argument.
    # @api private
    NAME = /\A[A-Za-z0-9][\w.-]*\z/

    # The options that turn an engine's JIT to each one that Runtime.new's
    # +jit+ takes. JRuby compiles Ruby to the JVM's bytecode, which the
    # JVM's own two JITs compile: :none turns JRuby's compiler off (the
    # JVM still compiles its interpreter), :c1 leaves the JVM only its
    # quick one, and :c2 only its optimizing one. (CRuby's are turned on
    # by variables: see JIT_VARIABLES.)
    # @api private
    FLAGS = {
      "jruby" => {none: %w[-Xcompile.mode=OFF], c1: %w[-J-XX:TieredStopAtLevel=1], c2: %w[-J-XX:-TieredCompilation]},
      "truffleruby" => {none: %w[--experimental-options --engine.Compilation=false]}
    }.freeze #: Hash[String, Hash[Symbol, Array[String]]]

    # CRuby's JITs, and none.
    # @api private
    CRUBY_JITS = %i[none yjit zjit].freeze

    # Every JIT +jit+ takes, on one engine or another.
    # @api private
    JITS = (CRUBY_JITS + FLAGS.values.flat_map(&:keys)).uniq.freeze

    # The variable that each engine takes options from. One that isn't here
    # may read none (ZRuby doesn't), so it's given none.
    # @api private
    OPTIONS = {"ruby" => "RUBYOPT", "jruby" => "JRUBY_OPTS", "truffleruby" => "TRUFFLERUBYOPT"}.freeze

    # The JITs that +engine+ (RUBY_ENGINE) can be told to run with.
    # @api private
    def self.jits(engine) = (engine == "ruby") ? CRUBY_JITS : (FLAGS[engine]&.keys || [])

    # The runtime that +text+ names: one of +config+'s (Config#runtime), or
    # else as .parse reads it.
    # @api private
    def self.named(text, config) = config.runtimes.fetch(text) { parse(text) }

    # A runtime as it's typed: a Ruby's version, as a version file names it
    # (ruby-4.0.1, jruby-10.1.3.0), or its path, then + and a JIT, if it's
    # to run with one ("ruby-4.0.1+zjit"), or that alone, for the runner's
    # Ruby ("+zjit").
    # @api private
    def self.parse(text)
      jit = JITS.find { |known| text.end_with?("+#{known}") }
      ruby = jit ? text.delete_suffix("+#{jit}") : text
      new(text, ruby: ruby.empty? ? RbConfig.ruby : ruby, jit: jit)
    end

    # What .padding fills environments with.
    # @api private
    PAD = "DUEL_PAD"

    # What to add to each of +envs+, each a process's over +inherited+, so
    # that each has as many variables, of as many bytes in all: where a process's stack
    # starts moves with them, and the same code can be a few percent
    # slower in every process that starts it somewhere else.
    # @api private
    def self.padding(envs, inherited: ENV.to_hash)
      whole = ->(env) { inherited.merge(env).compact }
      most = envs.map { |env| whole.call(env).size }.max
      added = envs.map { |env| Array.new(most - whole.call(env).size) { |i| ["#{PAD}_#{i}", ""] }.to_h }
      bytes = envs.each_with_index.map do |env, i|
        whole.call(env.merge(added.fetch(i))).sum { |name, value| name.bytesize + value.bytesize }
      end
      added.zip(bytes).map { |names, size| names.merge(PAD => "." * (bytes.max - size)) }
    end

    # Its name, as reports have it.
    attr_reader :name

    # The JIT it was given (one of JITS), or nil for the Ruby's own default.
    attr_reader :jit

    # +ruby+ is a version, as a version file names it, installed with
    # rbenv, chruby, mise or asdf, or a Ruby's path (relative to +root+,
    # or else to the current directory),
    # or nil for the Ruby that each version would run on anyway. +jit+ is
    # one of JITS that the Ruby has, or nil for what it does by default.
    # +options+ (a String, or a list of them) are added to those the Ruby
    # is started with (in RUBYOPT, JRUBY_OPTS or TRUFFLERUBYOPT), and +env+
    # to its environment (nil unsets a variable). +java_home+ is the JVM
    # for JRuby. +bundle+ is false for a Ruby that Duel's bundle isn't
    # installed for, or that can't run Bundler: its workers start outside
    # the bundle.
    def initialize(name, ruby: nil, jit: nil, options: [], env: {}, java_home: nil, bundle: true, root: nil)
      @name = name
      given(:ruby, ruby, "a Ruby's version, or its path") { ruby.nil? || (ruby.instance_of?(String) && !ruby.empty?) }
      given(:jit, jit, "one of #{JITS.map(&:inspect).join(", ")}") { jit.nil? || JITS.include?(jit) }
      given(:options, options, "a String, or a list of them") { Config.strings?(options, empty: true) }
      given(:env, env, "a Hash of Strings (or nil, to unset one)") do
        env.instance_of?(Hash) && env.all? { |key, value| key.instance_of?(String) && (value.nil? || value.instance_of?(String)) }
      end
      given(:java_home, java_home, "a JVM's directory") { java_home.nil? || java_home.instance_of?(String) }
      given(:bundle, bundle, "true or false") { [true, false].include?(bundle) }
      @ruby = (ruby && Duel.path?(ruby)) ? File.expand_path(ruby, root) : ruby
      @jit = jit
      @options = [options].flatten
      @env = java_home ? {"JAVA_HOME" => File.expand_path(java_home, root)}.merge(env) : env
      @bundle = bundle
    end

    # The path of its Ruby, or nil for the Ruby a version would run on
    # anyway. One that isn't installed is an Error.
    # @api private
    def ruby
      asked = @ruby
      return asked if asked.nil? || Duel.path?(asked)

      Rubies.installed(asked) || raise(Error, "the runtime #{name} asks for Ruby #{asked}, which isn't installed with rbenv, chruby, " \
        "mise or asdf: install it, give its path, or name a runtime with c.runtime in .duel.rb")
    end

    # The engine (RUBY_ENGINE) of +ruby+, its Ruby, which may need its
    # environment to start (a JVM's, say).
    # @api private
    def engine(ruby) = Rubies.engine(ruby, outside.merge(@env))

    # What its workers on +ruby+ (whose engine is +engine+) get in their
    # environment, over the runner's own. A JIT that the
    # engine doesn't have is an Error, as are options that it wouldn't
    # read. The options aren't in it: see #with_options.
    # @api private
    def environment(ruby, engine)
      jit = @jit
      unless jit.nil? || Runtime.jits(engine).include?(jit)
        has = Runtime.jits(engine)
        raise Error, "the runtime #{name} asks for the JIT #{jit}, which #{engine} doesn't have: give " \
          "#{has.empty? ? "no JIT" : "one of #{has.join(", ")}"}"
      end

      env = outside.merge(Rubies.environment(ruby), @env, RUNTIME => name)
      JIT_VARIABLES.each { |known, variable| env[variable] = ("1" if jit.name == known) } if jit && engine == "ruby"
      # (They're CRuby's: exported for it, they'd have another engine's
      # workers fail, as they don't run its JITs. See Lane#check_jit.)
      env = JIT_VARIABLES.each_value.to_h { |variable| [variable, nil] }.merge(env) unless engine == "ruby"
      unless @options.empty? || OPTIONS.key?(engine)
        raise Error, "the runtime #{name} has options, and #{engine} reads none from its environment: give ruby: the path of " \
          "a script that runs it with them"
      end

      env
    end

    # +env+, its workers' on +engine+ (see #environment), with its options,
    # and its JIT's, after those in +env+, or else in +inherited+, the
    # runner's own. They're the workers' alone: the runner's options start
    # Bundler, where it's under it, which what prepares a version (and may
    # install its bundle) mustn't be told to.
    # @api private
    def with_options(env, engine, inherited: ENV)
      flags = FLAGS.dig(engine, @jit).to_a + @options
      return env if flags.empty?

      variable = OPTIONS.fetch(engine)
      env.merge(variable => [env.fetch(variable) { inherited[variable] }, flags].compact.join(" "))
    end

    # +ruby+, its Ruby's RUBY_DESCRIPTION, with the JIT it was given, which
    # only CRuby's says.
    # @api private
    def described(ruby) = @jit ? "#{ruby}, jit: #{@jit}" : ruby

    # What to try where its workers fail to start, if they start in the
    # bundle, or nil.
    # @api private
    def bundled
      if @bundle && ENV.key?("BUNDLE_GEMFILE")
        "The runtime #{name} loads the bundle: install it for that Ruby, or if it can't load Bundler, name the runtime in .duel.rb " \
          "with bundle: false"
      end
    end

    private

    # What starts its Ruby outside the bundle, where it's to be.
    def outside = @bundle ? {} : Rubies.unbundled

    # Fails unless the block says that +value+ is one that +option+ takes.
    def given(option, value, give)
      raise Error, "the runtime #{name}'s #{option}: is #{value.inspect}: give #{give}" unless yield
    end
  end
end
