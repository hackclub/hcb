# frozen_string_literal: true

module Api
  module V5
    # Checks what the token may do before anything is loaded. What its user may do
    # is for the policies.
    module ScopeEnforcement
      extend ActiveSupport::Concern

      private

      def enforce_scope!
        return if current_token.nil?

        operation = current_operation
        raise Api::V5::Error.insufficient_scope("admin:#{operation.admin}") if operation.admin && !api_access.admin_scope?(operation.admin)
        raise Api::V5::Error.not_authorized if operation.first_party? && !api_access.first_party?

        missing = operation.scopes.find { |scope| !api_access.scope?(scope) }
        return if missing.nil?
        raise Api::V5::Error.insufficient_scope(missing) unless operation.anonymous?

        # A token never sees less than no token does
        @downgraded = true
        response.headers["X-Missing-Scope"] = missing
      end

      # Runs once the request's shape is known to be right. An anonymous caller has
      # no scopes to check: they see the public version of anything they expand.
      def enforce_expand_scopes!
        return if anonymous?

        missing = expand_names.filter_map { |name| current_operation.expand[name] }.find { |scope| !api_access.scope?(scope) }
        raise Api::V5::Error.insufficient_scope(missing) if missing
      end

    end
  end
end
