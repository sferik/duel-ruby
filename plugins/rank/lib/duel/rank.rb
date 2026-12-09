# frozen_string_literal: true

require "duel"
require_relative "rank/version"

module Duel
  # Ranks alternatives in one version: `duel rank` measures each entry of
  # a rank (duel_rank) against every one after it, in this tree, and fails
  # where a later one is faster than an earlier one.
  #
  #   # .duel.rb
  #   Duel.configure { |c| c.use :rank }
  #
  # Ranks go in files of their own (duel/**/*_rank.rb, or as
  # c.files(:rank) says), which `duel rank` loads, in each of its
  # workers, and nothing else: `duel` never does.
  module Rank
    Duel.plugin(:rank, self)

    # The files of ranks, unless .duel.rb says (c.files(:rank)).
    FILES = "duel/**/*_rank.rb"

    # What a rank's pairs are judged on: their timings alone, as two
    # entries' counts are theirs to differ in.
    JUDGE = %i[timed].freeze #: Array[judged]

    # Configures Duel for the plugin (c.use :rank): the kind of run of
    # `duel rank`, :rank, whose workers load the files of ranks. Returns
    # the kind.
    def self.configure(config) = config.mode(:rank, files: FILES)

    # The DSL method of files of ranks (see Duel::DSL.add).
    module DSL
      # Defines a rank: +order+, the entries it claims are fastest first
      # (a backend's name, say), each run by the block, given it. `duel
      # rank` measures each entry against every one after it (a pair, a
      # benchmark of its own: "+name+: a before b"), and fails if a later
      # one is faster than an earlier one, by more than +limit+ (a ratio,
      # CPU time's limit by default: c.measure("cpu", limit:), or the
      # run's --limit) as surely as `duel` fails a regression. A pair
      # within it is in order, whichever is faster: so +limit+ is how
      # close two entries may be and sit in either order. (Being within it
      # isn't transitive, so neighbors alone wouldn't do: each within it
      # of the next, the last could be faster than the first by much
      # more.)
      #
      #   duel_rank "parse: backends", order: MyLib::BACKENDS, skip: ->(backend) { MyLib.missing(backend) } do |backend|
      #     once { @input = File.read("doc.json") } # not timed
      #     MyLib.parse(@input, backend: backend)   # timed
      #   end
      #
      # A rank anywhere but a file of ranks fails, as a benchmark in a
      # rank's file does.
      #
      # +skip+, a lambda (or anything that responds to #call), leaves out
      # what this Ruby can't run: given each entry, it returns why it
      # can't (a String), or nil. `duel rank` says what was left out, and
      # why, once, and so does its report. Each entry is named by its
      # #to_s, and each name must be its own.
      #
      # Pairs are judged on their timings alone (CPU time), never their
      # counts: +cpu+ says whose, the benchmark thread's (:thread, the
      # default) or the whole process's (:process). The thread's leaves out
      # what an entry does on other threads, a JVM's garbage collection
      # among it, and neither counts time it spends waiting. With a second
      # parameter, the block is run once a sample, given the entry and how
      # many iterations to do (see Duel::DSL#duel).
      #
      # +cases+, a Hash of inputs by name (or a list of them), makes each
      # sample run every case, the block given the entry and the case's
      # input (and then the iterations, with a third parameter), and judges
      # an entry by the geometric mean of its cases' CPU times: each case
      # counts as much as another, however long it takes, as a benchmark
      # script's mean over its inputs does. The hooks are #duel's, and run
      # for each entry.
      def duel_rank(name, order:, skip: nil, cases: nil, limit: nil, cpu: :thread, **hooks, &body)
        Duel::DSL.only_in(:rank, "duel_rank", name)
        DSL.check(name, order, skip, cases, limit, cpu, hooks, body)
        raise ArgumentError, "duplicate rank #{name.inspect}" if Duel.record("ranks").key?(name)

        left_out = {} #: Hash[String, String]
        kept = order.reject do |entry|
          why = skip&.call(entry)
          left_out[entry.to_s] = why.to_s if why
        end
        # (A worker of `duel rank` runs the earlier entry on the head's
        # side, the later on the base's: see Duel.side.)
        head = Duel.side == "head"
        pairs = DSL.pairs(name, kept)
        taken = pairs.each_key.find { |pair| Duel.benchmarks.key?(pair) }
        raise ArgumentError, "duplicate benchmark #{taken.inspect}" if taken

        names = cases && Definition.case_names(cases)
        pairs.each do |pair, (earlier, after)|
          rank = {"name" => name, "earlier" => earlier.to_s, "later" => after.to_s, "limit" => limit&.to_f, "cpu" => cpu.to_s, "cases" => names}
          duel(pair, judge: JUDGE, mode: :rank, meta: {"rank" => rank}, entry: head ? earlier : after, cases:, cpu:, **hooks, &body)
        end
        Duel.record("ranks")[name] = {"order" => order.map(&:to_s), "left_out" => left_out}
      end

      # Each pair of a rank +name+d, of the entries it +kept+, by its name
      # ("+name+: a before b"): every earlier entry with every later one.
      # Fails where two pairs would have one name, as entries with
      # " before " in theirs can make.
      # @api private
      def self.pairs(name, kept)
        pairs = {} #: Hash[String, [untyped, untyped]]
        kept.combination(2) do |earlier, after|
          pair = "#{name}: #{earlier} before #{after}"
          if (other = pairs[pair])
            raise ArgumentError, "duel_rank #{name.inspect}: #{other.map(&:to_s)} and #{[earlier, after].map(&:to_s)} " \
              "would both be the pair #{pair.inspect}: give the entries names that don't have \" before \" in them"
          end

          pairs[pair] = [earlier, after]
        end
        pairs
      end

      # Fails unless a rank +name+d has an +order+ (an Array, of entries
      # whose names differ), a +skip+ (nil, or what responds to #call),
      # +cases+ (nil, or a Hash, whose names differ, or an Array, of one
      # case or more), a +limit+ (nil, or a finite ratio above 1), a +cpu+
      # (:thread or :process), +hooks+ of Duel's (see Duel::HOOKS) and a
      # +body+ that takes the entry (and the case, with cases, and the
      # iterations, at most, but not with around_iteration).
      # @api private
      def self.check(name, order, skip, cases, limit, cpu, hooks, body)
        raise ArgumentError, "duel_rank #{name.inspect}: order: is an Array of the entries, fastest first, not #{order.inspect}" unless order.is_a?(Array)

        repeated = twice(order.map(&:to_s))
        raise ArgumentError, "duel_rank #{name.inspect}: order: names #{repeated.join(", ")} more than once" unless repeated.empty?
        unless skip.nil? || skip.respond_to?(:call)
          raise ArgumentError, "duel_rank #{name.inspect}: skip: is a lambda, given an entry, that says why it's left out, or nil, " \
            "not #{skip.inspect}"
        end
        check_cases(name, cases)
        # (A Complex is Numeric, but not above or below anything.)
        ratio = limit.nil? || (limit.is_a?(Numeric) && limit.real? && limit > 1 && limit.finite?)
        raise ArgumentError, "duel_rank #{name.inspect}: limit: is a ratio above 1 (1.05, say), not #{limit.inspect}" unless ratio
        raise ArgumentError, "duel_rank #{name.inspect}: cpu: is :thread or :process, not #{cpu.inspect}" unless %i[thread process].include?(cpu)

        unknown = hooks.keys - HOOKS
        raise ArgumentError, "duel_rank #{name.inspect}: no option #{unknown.join(", ")} (order, skip, cases, limit, cpu, #{HOOKS.join(", ")})" unless unknown.empty?

        check_body(name, cases, hooks, body)
      end

      # Fails unless a rank +name+d has +cases+ that are nil, or a Hash,
      # whose names differ, or an Array, of one case or more.
      # @api private
      def self.check_cases(name, cases)
        given = (cases.is_a?(Hash) || cases.is_a?(Array)) && !cases.empty?
        unless cases.nil? || given
          raise ArgumentError, "duel_rank #{name.inspect}: cases: is a Hash of inputs by name, or an Array of them, not #{cases.inspect}"
        end
        # (A list's names, its places, can't repeat.)
        repeated = cases && twice(Definition.case_names(cases))
        raise ArgumentError, "duel_rank #{name.inspect}: cases: names #{repeated.join(", ")} more than once (as a Symbol and a String, say)" if repeated&.any?
      end

      # Fails unless a rank +name+d's +body+ takes the entry (and the
      # case's input, with +cases+, and the iterations, at most, but not
      # where +hooks+ run around_iteration around each iteration).
      # @api private
      def self.check_body(name, cases, hooks, body)
        given = cases ? "the entry and the case's input" : "the entry"
        takes = cases ? [2, 3] : [1, 2]
        unless body && takes.include?(body.arity)
          parameters = cases ? "{ |entry, input| ... }, or { |entry, input, n| ... }" : "{ |entry| ... }, or { |entry, n| ... }"
          raise ArgumentError, "duel_rank #{name.inspect}: give the block #{given} to run: #{parameters}"
        end
        return unless hooks.key?(:around_iteration) && body.arity == takes.last

        raise ArgumentError, "duel_rank #{name.inspect}: around_iteration runs around each iteration: give the benchmark's block #{given} alone"
      end

      # The names in +names+ more than once.
      # @api private
      def self.twice(names) = names.tally.select { |_, count| count > 1 }.keys
    end
  end
end
