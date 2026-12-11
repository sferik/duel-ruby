# frozen_string_literal: true

# What a metric's start_sample is given, as Duel gives it: a sample of one
# iteration, of a benchmark judged on what +judge+ says (:timed alone for
# one with threads of its own).
def sample(judge)
  benchmark = Duel::Definition.new("work", Duel::DSL.judged("work", judge), __FILE__, -> {})
  Data.define(:n, :benchmark).new(n: 1, benchmark:)
end

# Loads this version's extension (Duel::GVL::Hook), as a worker that uses
# the plugin does, and checks it's this version's own build:
# the candidate's lib/ is on the load path too, behind this version's,
# so a baseline whose build left none would quietly measure the
# candidate's. A worker loads its own copy of the build, out of lib/
# (see Duel::Lane.copy_native), so it's the file that was copied that's
# checked.
def load_hook
  raise "the extension isn't built (bundle exec rake compile)" unless Duel::GVL.load_extension

  lib = File.realpath(File.expand_path("../..", Duel::GVL.method(:load_extension).source_location.first))
  extension = $LOADED_FEATURES.find { |feature| feature.end_with?("/duel_gvl/duel_gvl.#{RbConfig::CONFIG["DLEXT"]}") }
  built = extension && Duel::Worker.original(File.realpath(extension), Duel::Worker.copies)
  raise "the extension loaded is #{extension}, not this version's (in #{lib})" unless built&.start_with?(File.join(lib, ""))
end

# +metric+'s methods that start and stop a sample, as this version of the
# plugin names them (start_sample and stop_sample, or, before them, start
# and stop: Duel's own Metric, the runner's, may have both).
def sample_methods(metric)
  return [metric.method(:start_sample), metric.method(:stop_sample)] if metric.class.method_defined?(:start_sample, false)

  [metric.method(:start), metric.method(:stop)]
end
