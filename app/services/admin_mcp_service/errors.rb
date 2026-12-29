# frozen_string_literal: true

module AdminMcpService
  module Errors
    class BaseError < StandardError
      attr_reader :code

      def initialize(message, code: "error")
        @code = code
        super(message)
      end

    end

    class InvalidPlan < BaseError
      def initialize(message) = super(message, code: "invalid_plan")

    end

    class UnknownResource < BaseError
      def initialize(message) = super(message, code: "unknown_resource")

    end

    class UnknownAction < BaseError
      def initialize(message) = super(message, code: "unknown_action")

    end

    class ScopeDenied < BaseError
      def initialize(message) = super(message, code: "scope_denied")

    end

    class ForbiddenCredential < BaseError
      def initialize(message) = super(message, code: "forbidden_credential")

    end

    class NotAuthorized < BaseError
      def initialize(message) = super(message, code: "not_authorized")

    end

    class ProhibitedAction < BaseError
      def initialize(message) = super(message, code: "prohibited_action")

    end
  end
end
