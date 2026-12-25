# frozen_string_literal: true

require_relative "config"

module Duel
  # The files that a run is of where it's given some (--file), instead of
  # those that its configuration names: ones of benchmarks, which its
  # workers load, and scripts, which define none, and so are each measured
  # whole, as a process benchmark (see DSL#duel_process). Or the code it's
  # given (-e), each the body of a benchmark.
  # @api private
  module GivenFiles
    # What a file that defines something for Duel to run calls: duel, or
    # another DSL method of its own or a plugin's (duel_process, or
    # duel-rank's duel_rank).
    DEFINES = /\A(?:duel(?:_\w+)?|⚔️?)\z/

    # A line with a call of one, as text, for where Prism won't load (see
    # Config.prism?). A comment isn't one.
    LINE = /\A[^#]*(?<![\p{Word}.@$:\/"'-])(?:self\.)?(?:duel(?:_\p{Word}+)?|⚔️?)(?![\p{Word}?!\/-])/

    # How a worker is told of each (see .environment).
    FILE = "file:"
    SCRIPT = "script:"
    CODE = "code:"

    # What starts code among the files that a worker loads (see .load), as
    # no file's whole path does.
    INLINE = "-e "

    # The most characters of a benchmark's name that its code gives it.
    NAME = 48

    # What tells a worker of a run of +mode+'s (see Duel.mode) to load
    # +files+, by their paths, and no others, and those of them that are
    # scripts. A file that +config+ names too is one of benchmarks, however
    # it defines them. Only `duel`'s kind of run measures a script: another
    # has nothing to run in one, which is an Error, nor in +code+.
    def self.environment(files, config, mode, code: [])
      raise Error, "#{DSL.run_of(mode)} runs no benchmark of code it's given (-e)" unless mode == :duel || code.empty?

      scripts = files - config.matching(config.files(mode))
      scripts = scripts.reject { |path| defines?(path) }
      unless mode == :duel || scripts.empty?
        raise Error, "#{short(scripts.fetch(0), config.root)} defines nothing for #{DSL.run_of(mode)} to run (--file)"
      end

      # (Code may have lines of its own.)
      given = files.map { |path| "#{scripts.include?(path) ? SCRIPT : FILE}#{path}" } + code.map { |text| "#{CODE}#{[text].pack("m0")}" }
      {FILES => given.join("\n")}
    end

    # The scripts that +environment+ (see .environment) names.
    def self.scripts(environment) = named(environment, SCRIPT)

    # The files that a worker loads: those that +environment+ names, once
    # its scripts are defined as benchmarks, and then its code (see
    # .run), or else +config+'s.
    def self.load(config, environment = ENV)
      return config.files_of(Duel.mode) unless environment.key?(FILES)

      scripts(environment).each do |path|
        name = name_of(path, config.root)
        process = {"command" => nil, "code" => nil, "runs" => nil, "reported" => false, "script" => path} #: Definition::process
        Duel.benchmarks[name] = Definition.new(name, PROCESS_JUDGE, path, nil, {}, process)
      end
      code = named(environment, CODE).map do |text|
        decoded = text.unpack1("m0") #: String
        INLINE + decoded.force_encoding(Encoding::UTF_8)
      end
      named(environment, FILE) + code
    end

    # Loads +file+, one of .load's: where it's code, as if a file had a
    # benchmark with that as its body, called for it.
    def self.run(file)
      return Kernel.load(file) unless file.start_with?(INLINE)

      code = file.delete_prefix(INLINE)
      # (Its first line is the first of -e, as Ruby's is. On lines of its
      # own, what ends in a comment doesn't hide the end.)
      eval("duel(#{called(code).dump}) do\n#{code}\nend", TOPLEVEL_BINDING, "-e", 0) # rubocop:disable Security/Eval, Style/EvalWithLocation
    end

    # What a benchmark of +code+ is called: the code, on one line, as much
    # of it as fits, with a number where another has that name.
    def self.called(code)
      line = code.split.join(" ")
      name = (line.size > NAME) ? "#{line[0, NAME - 3]}..." : line
      return name unless Duel.benchmark?(name)

      number = 2
      number += 1 while Duel.benchmark?("#{name} (#{number})")
      "#{name} (#{number})"
    end

    # What the script at +path+ is called: its path (see .short), and that
    # it's measured whole, for every report to say so.
    def self.name_of(path, root) = "#{short(path, root)} (whole process)"

    # +path+, from +root+ where it's in it.
    def self.short(path, root) = path.delete_prefix(File.join(root, ""))

    # Whether the file at +path+ calls a method that defines something for
    # Duel to run (see DEFINES), on no receiver but self.
    def self.defines?(path)
      return defined_in?(Prism.parse_file(path).value) if Config.prism?

      File.foreach(path, encoding: Encoding::UTF_8).any? { |line| line.scrub.match?(LINE) }
    end

    # Whether +node+, a Prism node, or one in it, is such a call.
    def self.defined_in?(node)
      return true if node.type == :call_node && [nil, :self_node].include?(node.receiver&.type) && node.name.match?(DEFINES)

      node.compact_child_nodes.any? { |child| defined_in?(child) }
    end

    # The paths that +environment+ names as +kind+ (FILE or SCRIPT).
    def self.named(environment, kind)
      environment.fetch(FILES).lines(chomp: true).filter_map { |line| line.delete_prefix(kind) if line.start_with?(kind) }
    end
    private_class_method :named, :defined_in?, :called
  end
end
