# frozen_string_literal: true

module AdminMcpService
  # Shared public Doorkeeper application for Admin MCP clients (RFC 7591 + PKCE S256).
  # Mirrors McpService::OauthApplication so any MCP client (Claude chat, Claude Code,
  # Cursor, unattended agents) can connect with zero manual token wrangling (W1).
  module OauthApplication
    UID = "hcb-admin-mcp"
    NAME = "HCB Admin MCP"

    module_function

    def find_or_create!
      Doorkeeper::Application.create_with(
        name: NAME,
        redirect_uri: "http://localhost/",
        scopes: AdminMcpController::SCOPE,
        confidential: false,
        owner: User.system_user
      ).find_or_create_by!(uid: UID)
    rescue ActiveRecord::RecordNotUnique
      retry
    end

    def allowed_redirect_uri?(value)
      McpService::OauthApplication.allowed_redirect_uri?(value)
    end

    def resource_allowed?(resource)
      return true if resource.blank?

      expected = McpService::OauthApplication.normalize_resource("#{Current.request_base_url}/mcp/admin")
      Array(resource).all? { |value| value.is_a?(String) && McpService::OauthApplication.normalize_resource(value) == expected }
    end
  end
end
