# frozen_string_literal: true

module Api
  module V5
    # One log line for each request, with names and IDs only: never a token, a
    # key, or anything from the query or the body.
    module RequestLogging
      extend ActiveSupport::Concern

      def append_info_to_payload(payload)
        super
        operation = @current_operation
        return if operation.nil?

        payload[:api] = {
          api_version: 5, operation_id: operation.id, transport: Current.api_transport, mcp_tool: request.env["hcb.mcp.tool"],
          authorization_id: current_authorization&.public_id, application: application_name, user_id: current_user&.id,
          organization_id: @acting_organization&.id, rate_class: operation.rate, error_code: @error_code,
          idempotency: @idempotency_outcome || :none, confirmation: @confirmation_outcome || :none, downgraded: @downgraded || false
        }.compact
      end

      private

      def application_name
        return if current_authorization.nil?

        current_authorization.personal_access_token? ? "pat" : current_authorization.application&.name
      end

      def tag_request
        operation = current_operation
        Appsignal::Transaction.current.set_action(operation.id)
        Appsignal.add_tags({ operation_id: operation.id, transport: Current.api_transport, mcp_tool: request.env["hcb.mcp.tool"] }.compact)
      end

      def process_action(...)
        super
      ensure
        if @current_operation
          Appsignal.add_tags(application: application_name) if current_authorization
          Appsignal.increment_counter("v5_requests", 1, operation: @current_operation.id, status: "#{status / 100}xx")
        end
      end

    end
  end
end
