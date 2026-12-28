# frozen_string_literal: true

module AdminMcp
  # A mistake the agent can read and fix. Its message is sent back as is, so it
  # says what to do next and never includes data the agent couldn't already see.
  class Error < StandardError; end
end
