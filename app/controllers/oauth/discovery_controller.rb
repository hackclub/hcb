# frozen_string_literal: true

module Oauth
  # OAuth discovery documents for MCP clients, which find everything they need
  # from the MCP server URL alone:
  #
  #   /mcp → 401 with WWW-Authenticate pointing at
  #   /.well-known/oauth-protected-resource/mcp (RFC 9728) → names HCB as the
  #   authorization server → /.well-known/oauth-authorization-server (RFC 8414)
  class DiscoveryController < ActionController::API
    before_action :require_launched
    before_action :allow_cross_origin

    def protected_resource
      render json: HcbMcp.protected_resource_metadata.to_h
    end

    def authorization_server
      base_url = HcbMcp.base_url

      render json: {
        issuer: HcbMcp.issuer,
        authorization_endpoint: "#{base_url}/api/v4/oauth/authorize",
        token_endpoint: "#{base_url}/api/v4/oauth/token",
        revocation_endpoint: "#{base_url}/api/v4/oauth/revoke",
        registration_endpoint: "#{base_url}/api/v4/oauth/register",
        scopes_supported: HcbMcp::SCOPES,
        response_types_supported: ["code"],
        response_modes_supported: ["query"],
        grant_types_supported: ["authorization_code", "refresh_token"],
        token_endpoint_auth_methods_supported: HcbMcp::ClientRegistration::SUPPORTED_AUTH_METHODS,
        revocation_endpoint_auth_methods_supported: HcbMcp::ClientRegistration::SUPPORTED_AUTH_METHODS,
        code_challenge_methods_supported: ["S256"],
        client_id_metadata_document_supported: true,
        service_documentation: "#{base_url}/my/settings/integrations",
      }
    end

    private

    def require_launched
      head :not_found unless HcbMcp.launched?
    end

    # Browser-based MCP clients (like the MCP Inspector) read these too.
    def allow_cross_origin
      response.headers["Access-Control-Allow-Origin"] = "*"
      response.headers["Cache-Control"] = "public, max-age=3600"
    end

  end
end
