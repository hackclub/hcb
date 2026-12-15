# frozen_string_literal: true

module HcbMcp
  # Resolves the bearer token on an MCP request to an HCB ApiToken. Only tokens
  # Doorkeeper issued to an MCP client are accepted (the RFC 8707 audience
  # check: those clients' tokens are bound to this resource), so a v4 API token
  # can't be replayed here.
  #
  # Messages end up in the WWW-Authenticate header, so they never include the token.
  class TokenVerifier < MCP::Server::OAuth::TokenVerifier
    def initialize(context)
      super()
      @context = context
    end

    def verify(token)
      api_token = ApiToken.find_by(token:)

      raise MCP::Server::OAuth::InvalidTokenError, "The access token is invalid, expired, or revoked" unless api_token&.accessible?
      raise MCP::Server::OAuth::InvalidTokenError, "The access token was not issued for the HCB MCP server" unless HcbMcp.mcp_token?(api_token)

      user = api_token.user
      raise MCP::Server::OAuth::InvalidTokenError, "This HCB account is locked" if user.locked?
      raise MCP::Server::OAuth::InvalidTokenError, "The HCB MCP server isn't available for this account" unless HcbMcp.enabled_for?(user)

      api_token.touch_last_used_at
      @context.api_token = api_token

      MCP::Server::OAuth::AccessToken.new(
        token:,
        client_id: api_token.application.uid,
        scopes: api_token.scopes.to_a,
        expires_at: api_token.expires_at&.to_i,
        subject: user.public_id,
        issuer: HcbMcp.issuer,
        audience: HcbMcp.resource_url,
        resource: HcbMcp.resource_url,
      )
    end

  end
end
