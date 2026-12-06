# frozen_string_literal: true

require "duel/testing"

# Duel's tests fake their workers as a plugin's tests do (see
# Duel::Testing.with_fake_workers).
FakeWorkers = Duel::Testing::FakeWorkers

class DuelTest
  # Yields FakeWorkers that every WorkerProcess.new makes during the
  # block.
  def with_fake_workers(&) = Duel::Testing.with_fake_workers(&)
end
