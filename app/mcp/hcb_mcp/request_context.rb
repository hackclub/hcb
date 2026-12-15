# frozen_string_literal: true

module HcbMcp
  # Who an MCP request acts as. Filled in by HcbMcp::TokenVerifier once the
  # transport has checked the bearer token, and handed to every tool through
  # `server_context[:hcb]`.
  class RequestContext
    attr_reader :api_token

    def api_token=(api_token)
      @api_token = api_token
      @pundit_user = nil
    end

    def user
      api_token&.user
    end

    def application
      api_token&.application
    end

    def authenticated?
      api_token.present?
    end

    def scope?(scope)
      api_token.present? && api_token.scopes.include?(scope)
    end

    # The same Pundit context the v4 API uses: an admin's MCP token acts with
    # their ordinary membership, never their admin powers (MCP tokens carry no
    # admin scopes).
    def pundit_user
      @pundit_user ||= ApiAdminContext.new(user, api_token)
    end

  end
end
