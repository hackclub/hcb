# frozen_string_literal: true

module Api
  module V5
    # Works out who is calling. A token that's wrong in any way is refused, even
    # where no token is needed: it never falls back to an anonymous request.
    module Authentication
      extend ActiveSupport::Concern

      attr_reader :current_user, :current_token, :current_authorization

      # Who policies judge. Nobody, for an anonymous request or one whose token
      # can't read this (see ScopeEnforcement).
      def policy_user = @downgraded ? nil : current_user
      def authz_api_access = anonymous? ? nil : Authz::ApiAccess.new(token: current_token, resource: nil)
      def api_access = authz_api_access

      private

      def anonymous? = current_token.nil? || @downgraded

      def authenticate!
        if (authorization = request.env["hcb.api.authorization"])
          authenticate_internally(authorization)
        elsif request.authorization.blank? && request.env["hcb.api.token"].nil?
          raise Api::V5::Error.invalid_auth unless current_operation.anonymous?
        else
          token = request.env["hcb.api.token"] || authenticate_with_http_token { |value, _options| ApiToken.by_token(value) }
          raise Api::V5::Error.invalid_auth unless token && usable_token?(token)

          @current_token = token
          @current_authorization = token.api_authorization
          @current_user = token.user
          token.touch_last_used_at
          current_authorization.touch_last_used_at
        end

        raise Api::V5::Error.not_found unless api_enabled?
      end

      # A job acting for someone who asked for it with this authorization earlier.
      # The token they used may have been refreshed since.
      def authenticate_internally(authorization)
        raise Api::V5::Error.invalid_auth unless authorization.active?

        @current_authorization = authorization
        @current_user = authorization.user
        @current_token = ApiToken.new(user: authorization.user, api_authorization: authorization, scopes: authorization.scopes)
      end

      def usable_token?(token)
        authorization = token.api_authorization

        token.accessible? && authorization.present? && authorization.active? && authorization.mcp? == (Current.api_transport == :mcp)
      end

      # MCP has flags of its own (see McpController)
      def api_enabled?
        return true if Current.api_transport == :mcp

        current_user ? Flipper.enabled?(:api_v5_2026, current_user) : Flipper.enabled?(:api_v5_2026)
      end

      def info_for_paper_trail
        { api_token_id: current_token&.id }
      end

      # PaperTrail records the token before we know it, so it's set again here.
      def set_paper_trail_whodunnit
        super
        set_paper_trail_controller_info
      end
    end
  end
end
