# frozen_string_literal: true

# The OAuth pieces MCP clients need to sign a user in without any setup:
# discovery documents that point them at HCB's Doorkeeper, and a registration
# endpoint (RFC 7591) that hands every client the one shared application.
# The authorization and token endpoints themselves are Doorkeeper's.
class McpOauthController < ActionController::API
  # RFC 9728: tells clients which authorization server issues tokens for /mcp.
  def protected_resource
    render json: {
      resource: mcp_url,
      authorization_servers: [issuer],
      scopes_supported: [McpController::SCOPE],
      bearer_methods_supported: ["header"],
      resource_name: "HCB"
    }
  end

  # RFC 8414: describes HCB's Doorkeeper to MCP clients.
  def authorization_server
    render json: {
      issuer:,
      authorization_endpoint: oauth_authorization_url,
      token_endpoint: oauth_token_url,
      revocation_endpoint: oauth_revoke_url,
      registration_endpoint: mcp_oauth_register_url,
      scopes_supported: McpService::OauthApplication::SCOPES,
      response_types_supported: ["code"],
      grant_types_supported: ["authorization_code", "refresh_token"],
      code_challenge_methods_supported: ["S256"],
      token_endpoint_auth_methods_supported: ["none"]
    }
  end

  # RFC 7591, minus the new application: every client gets the one shared
  # application (see McpService::OauthApplication). Nothing is stored.
  def register
    redirect_uris = Array(params[:redirect_uris]).map(&:to_s).compact_blank

    if redirect_uris.empty? || !redirect_uris.all? { |uri| McpService::OauthApplication.allowed_redirect_uri?(uri) }
      return render status: :bad_request, json: {
        error: "invalid_redirect_uri",
        error_description: "Callbacks must use https, http on localhost, or an app's own scheme"
      }
    end

    application = McpService::OauthApplication.find_or_create!
    scope = params[:scope] == AdminMcpController::SCOPE ? AdminMcpController::SCOPE : McpController::SCOPE

    render status: :created, json: {
      client_id: application.uid,
      client_id_issued_at: application.created_at.to_i,
      client_name: application.name,
      redirect_uris:,
      grant_types: ["authorization_code", "refresh_token"],
      response_types: ["code"],
      token_endpoint_auth_method: "none",
      scope:
    }
  end

  private

  def issuer
    root_url.chomp("/")
  end

end
