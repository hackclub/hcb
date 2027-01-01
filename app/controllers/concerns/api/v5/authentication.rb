# frozen_string_literal: true

module Api
  module V5
    # Works out who is calling. A token that's wrong in any way is refused, even
    # where no token is needed: it never falls back to an anonymous request.
    module Authentication
      extend ActiveSupport::Concern

      attr_reader :current_user, :current_token, :current_authorization

      # Who policies judge. Nobody, for an anonymous request.
      def policy_user = current_user
      def authz_api_access = current_token && Authz::ApiAccess.new(token: current_token, resource: nil)
      def api_access = authz_api_access

      private

      def authenticate!
        if request.authorization.blank?
          raise Api::V5::Error.invalid_auth unless current_operation.anonymous?

          return
        end

        token = authenticate_with_http_token { |value, _options| ApiToken.by_token(value) }
        raise Api::V5::Error.invalid_auth unless token && usable_token?(token)

        @current_token = token
        @current_authorization = token.api_authorization
        @current_user = token.user
        token.touch_last_used_at
        current_authorization.touch_last_used_at
      end

      # MCP tokens only work through the MCP server, and other tokens never do.
      def usable_token?(token)
        authorization = token.api_authorization

        token.accessible? && authorization.present? && authorization.active? && authorization.mcp? == (Current.api_transport == :mcp)
      end

    end
  end
end
