# frozen_string_literal: true

# OAuth discovery and dynamic registration for HCB's Admin MCP server (/admin/mcp).
# Uses RFC 8414 path-inserted issuer (/admin/mcp) so clients discover the
# dedicated hcb-admin-mcp client and admin_mcp:* scopes independently from /mcp.
class AdminMcpOauthController < ActionController::API
  # RFC 9728: tells clients which authorization server issues tokens for /admin/mcp.
  def protected_resource
    render json: {
      resource: admin_mcp_url,
      authorization_servers: [issuer],
      scopes_supported: AdminMcpController::SCOPES,
      bearer_methods_supported: ["header"],
      resource_name: "HCB Admin"
    }
  end

  # RFC 8414: describes HCB's Doorkeeper configuration for /admin/mcp.
  def authorization_server
    render json: {
      issuer:,
      authorization_endpoint: oauth_authorization_url,
      token_endpoint: oauth_token_url,
      revocation_endpoint: oauth_revoke_url,
      registration_endpoint: admin_mcp_oauth_register_url,
      scopes_supported: AdminMcpController::SCOPES,
      response_types_supported: ["code"],
      grant_types_supported: ["authorization_code"],
      code_challenge_methods_supported: ["S256"],
      token_endpoint_auth_methods_supported: ["none"]
    }
  end

  # RFC 7591: hands out the shared public hcb-admin-mcp application if every
  # requested redirect URI passes the strict Admin MCP allowlist.
  def register
    redirect_uris = Array(params[:redirect_uris]).map(&:to_s).compact_blank

    if redirect_uris.empty? || !redirect_uris.all? { |uri| AdminMcpService::OauthApplication.allowed_redirect_uri?(uri) }
      return render status: :bad_request, json: {
        error: "invalid_redirect_uri",
        error_description: "Callbacks must use http on localhost, an allowlisted https MCP host, or an allowlisted desktop client scheme"
      }
    end

    application = AdminMcpService::OauthApplication.find_or_create!

    render status: :created, json: {
      client_id: application.uid,
      client_id_issued_at: application.created_at.to_i,
      client_name: application.name,
      redirect_uris:,
      grant_types: ["authorization_code"],
      response_types: ["code"],
      token_endpoint_auth_method: "none",
      scope: AdminMcpController::READ_SCOPE
    }
  end

  private

  def issuer
    admin_mcp_url
  end

end
