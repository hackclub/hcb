# frozen_string_literal: true

# The OAuth pieces MCP clients need to sign a user in without any setup:
# discovery documents that point them at HCB's Doorkeeper, and a registration
# endpoint (RFC 7591) that hands every client the one shared application.
# The authorization and token endpoints themselves are Doorkeeper's.
class McpOauthController < ActionController::API
  # Registration is unauthenticated and can add callbacks to the shared application.
  rate_limit to: 20, within: 1.hour, only: :register,
             with: -> { render json: { error: "slow_down" }, status: :too_many_requests }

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
      scopes_supported: [McpController::SCOPE],
      response_types_supported: ["code"],
      grant_types_supported: ["authorization_code", "refresh_token"],
      code_challenge_methods_supported: ["S256"],
      token_endpoint_auth_methods_supported: ["none"]
    }
  end

  # RFC 7591, minus the new application: every client gets the one shared
  # application (see McpService::OauthApplication).
  def register
    requested = Array(params[:redirect_uris]).map(&:to_s).compact_blank
    normalized = requested.map { |uri| McpService::OauthApplication.normalize_redirect_uri(uri) }

    if requested.empty? || normalized.include?(nil)
      return render status: :bad_request, json: {
        error: "invalid_redirect_uri",
        error_description: "Callbacks must be on localhost, 127.0.0.1, or [::1], or one of: #{McpService::OauthApplication::HOSTED_REDIRECT_URIS.to_sentence}"
      }
    end

    application = McpService::OauthApplication.allow_redirect_uris!(normalized.uniq)

    render status: :created, json: {
      client_id: application.uid,
      client_id_issued_at: application.created_at.to_i,
      client_name: application.name,
      redirect_uris: requested,
      grant_types: ["authorization_code", "refresh_token"],
      response_types: ["code"],
      token_endpoint_auth_method: "none",
      scope: McpController::SCOPE
    }
  rescue McpService::OauthApplication::TooManyRedirectUris => e
    render status: :bad_request, json: { error: "invalid_client_metadata", error_description: e.message }
  end

  private

  def issuer
    root_url.chomp("/")
  end

end
