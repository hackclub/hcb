# frozen_string_literal: true

class AdminMcpOauthController < ActionController::API
  # RFC 9728 protected resource metadata for /mcp/admin.
  def protected_resource
    render json: {
      resource: admin_mcp_url,
      authorization_servers: [issuer],
      scopes_supported: [AdminMcpController::SCOPE],
      bearer_methods_supported: ["header"],
      resource_name: "HCB Admin MCP"
    }
  end

  # RFC 7591 dynamic client registration returning the shared public Admin MCP app.
  def register
    redirect_uris = Array(params[:redirect_uris]).map(&:to_s).compact_blank

    if redirect_uris.empty? || !redirect_uris.all? { |uri| AdminMcpService::OauthApplication.allowed_redirect_uri?(uri) }
      return render status: :bad_request, json: {
        error: "invalid_redirect_uri",
        error_description: "Callbacks must use https, http on localhost, or an app's own scheme"
      }
    end

    application = AdminMcpService::OauthApplication.find_or_create!

    render status: :created, json: {
      client_id: application.uid,
      client_id_issued_at: application.created_at.to_i,
      client_name: application.name,
      redirect_uris:,
      grant_types: ["authorization_code", "refresh_token"],
      response_types: ["code"],
      token_endpoint_auth_method: "none",
      scope: AdminMcpController::SCOPE
    }
  end

  private

  def issuer
    root_url.chomp("/")
  end

end
