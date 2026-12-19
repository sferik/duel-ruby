# frozen_string_literal: true

require_relative "test_helper"

# What the runner and a worker say to each other, over a socket.
class MessageTest < DuelTest
  cover "Duel::Message*"

  def test_sends_messages_in_turn_and_keeps_their_strings_encodings
    ours, theirs = socket_pair
    name = "caf\xE9".dup.force_encoding(Encoding::ISO_8859_1)
    Duel::Message.write(ours, {"name" => name, "n" => 3, "ratio" => 1.5, "ok" => true, "none" => nil})
    Duel::Message.write(ours, ["second"])

    first = Duel::Message.read(theirs)

    assert_equal({"name" => name, "n" => 3, "ratio" => 1.5, "ok" => true, "none" => nil}, first)
    assert_equal Encoding::ISO_8859_1, first.fetch("name").encoding, "not UTF-8, which JSON can't carry"
    assert_equal ["second"], Duel::Message.read(theirs), "each message alone, however many are waiting"
  ensure
    ours&.close
    theirs&.close
  end

  # What an error says may be in any encoding, where a report is UTF-8.
  def test_an_errors_text
    error = RuntimeError.new("caf\xE9\nmore")

    assert_equal "RuntimeError: caf\uFFFD\nmore", Duel::Message.why(error)
    {"caf\xE9" => "caf\uFFFD", "caf\xE9".b => "caf\uFFFD", "café".b => "café", "café".encode("UTF-16LE") => "café",
     "caf\xE9".dup.force_encoding("ISO-8859-1") => "café", "a\x81".dup.force_encoding("Windows-1252") => "a\uFFFD",
     "a\xFF".dup.force_encoding("EUC-JP") => "a\uFFFD", "café" => "café"}.each do |said, text|
      assert_equal [text, Encoding::UTF_8], Duel::Message.text(said).then { |it_says| [it_says, it_says.encoding] }
    end
  end

  def test_reads_nothing_once_the_other_end_has_closed
    ours, theirs = socket_pair
    ours.close

    assert_nil Duel::Message.read(theirs)
  ensure
    theirs&.close
  end
end
