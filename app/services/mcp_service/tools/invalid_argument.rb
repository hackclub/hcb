# frozen_string_literal: true

module McpService
  module Tools
    # Raised by a tool for input it can't use; Base reports the message to the model.
    class InvalidArgument < StandardError; end
  end
end
