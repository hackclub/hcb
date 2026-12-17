# frozen_string_literal: true

# The OAuth pieces MCP clients need to sign a user in without any setup:
# discovery documents that point them at HCB's Doorkeeper, and a registration
# endpoint (RFC 7591) that hands every client the one shared application.
# The authorization and token endpoints themselves are Doorkeeper's.
class McpOauthController < ActionController::API
  # RFC 9728: tells clients which authorization server issues tokens for /mcp (or /mcp/blazer).
  def protected_resource
    render json: {
      resource: blazer? ? mcp_blazer_url : mcp_url,
      authorization_servers: [blazer? ? mcp_blazer_url : issuer],
      scopes_supported: [oauth_scope],
      bearer_methods_supported: ["header"],
      resource_name: blazer? ? "HCB Blazer" : "HCB"
    }
  end

  # RFC 8414: describes HCB's Doorkeeper to MCP clients.
  def authorization_server
    render json: {
      issuer: blazer? ? mcp_blazer_url : issuer,
      authorization_endpoint: oauth_authorization_url,
      token_endpoint: oauth_token_url,
      revocation_endpoint: oauth_revoke_url,
      registration_endpoint: blazer? ? mcp_blazer_oauth_register_url : mcp_oauth_register_url,
      scopes_supported: [oauth_scope],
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

    application = blazer? ? McpService::OauthApplication.find_or_create_blazer! : McpService::OauthApplication.find_or_create!

    render status: :created, json: {
      client_id: application.uid,
      client_id_issued_at: application.created_at.to_i,
      client_name: application.name,
      redirect_uris:,
      grant_types: ["authorization_code", "refresh_token"],
      response_types: ["code"],
      token_endpoint_auth_method: "none",
      scope: oauth_scope
    }
  end

  private

  def blazer?
    request.path_parameters[:blazer] == true
  end

  def oauth_scope
    blazer? ? McpController::BLAZER_SCOPE : McpController::SCOPE
  end

  def issuer
    root_url.chomp("/")
  end

end
