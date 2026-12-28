# frozen_string_literal: true

module AdminMcp
  # Lets an MCP client find out how to sign in and register itself, like
  # McpOauthController does for /mcp. The difference is that registering makes
  # an application, so each agent can be told apart.
  class OauthController < ActionController::API
    # Registering needs no sign-in, so it can't be left open to flooding.
    rate_limit to: 20, within: 1.hour, only: :register, with: -> { render json: { error: "too_many_requests" }, status: :too_many_requests }

    def protected_resource
      render json: {
        resource: admin_mcp_url,
        authorization_servers: [admin_mcp_url],
        scopes_supported: [AdminMcp::SCOPE],
        bearer_methods_supported: ["header"],
        resource_name: "HCB admin"
      }
    end

    def authorization_server
      render json: {
        issuer: admin_mcp_url,
        authorization_endpoint: oauth_authorization_url,
        token_endpoint: oauth_token_url,
        revocation_endpoint: oauth_revoke_url,
        registration_endpoint: admin_mcp_oauth_register_url,
        scopes_supported: [AdminMcp::SCOPE],
        response_types_supported: ["code"],
        grant_types_supported: ["authorization_code", "refresh_token"],
        code_challenge_methods_supported: ["S256"],
        token_endpoint_auth_methods_supported: ["none"]
      }
    end

    def register
      redirect_uris = Array(params[:redirect_uris]).map(&:to_s).compact_blank
      if redirect_uris.empty? || redirect_uris.size > 10 || !redirect_uris.all? { |uri| uri.length < 500 && uri.exclude?("\n") && McpService::OauthApplication.allowed_redirect_uri?(uri) }
        return render status: :bad_request, json: { error: "invalid_redirect_uri", error_description: "Callbacks must use https, http on localhost, or an app's own scheme" }
      end

      application = OauthApplication.create!(name: params[:client_name], redirect_uris:)
      render status: :created, json: {
        client_id: application.uid,
        client_id_issued_at: application.created_at.to_i,
        client_name: application.name,
        redirect_uris:,
        grant_types: ["authorization_code", "refresh_token"],
        response_types: ["code"],
        token_endpoint_auth_method: "none",
        scope: AdminMcp::SCOPE
      }
    rescue ActiveRecord::RecordInvalid
      render status: :bad_request, json: { error: "invalid_client_metadata" }
    end

  end
end
