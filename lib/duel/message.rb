# frozen_string_literal: true

module Duel
  # What the runner and a worker say to each other, over the worker's
  # socket: plain Hashes, Arrays, Strings, numbers, true, false and nil,
  # marshaled. Not JSON: the worker would load json before it loads the
  # version it measures, and in json's own repository, every baseline
  # worker would load the candidate's json first, and the baseline's
  # over it. Marshal is Ruby's own, with nothing to load (so a version's
  # code is the first of it the worker loads), and it keeps a String's
  # encoding. (Both ends are Duel's own processes, and the socket is in
  # the run's own directory.)
  # @api private
  module Message
    # What +error+ is, and what it says (see .text).
    def self.why(error) = "#{error.class}: #{text(error.message)}"

    # +string+ in UTF-8, with a mark in place of each byte that can't be:
    # an error may say anything, in any encoding, and reports are JSON and
    # Markdown, which take nothing else.
    def self.text(string)
      binary = string.encoding == Encoding::BINARY
      (binary ? string.dup.force_encoding(Encoding::UTF_8) : string.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)).scrub
    end

    # Sends +message+ over +io+.
    def self.write(io, message) = io.write(Marshal.dump(message))

    # The next message over +io+, or nil once the other end has closed it.
    def self.read(io)
      Marshal.load(io)
    rescue EOFError
      nil
    end
  end
end
