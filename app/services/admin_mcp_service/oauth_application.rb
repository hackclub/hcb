# frozen_string_literal: true

module AdminMcpService
  # The dedicated Doorkeeper application for HCB's Admin MCP server (/admin/mcp).
  #
  # Unlike the user-facing McpService::OauthApplication, this client only allows
  # loopback callbacks, explicitly allowlisted HTTPS MCP client hosts, and known
  # desktop client schemes—never arbitrary https:// hosts or unknown schemes.
  module OauthApplication
    UID = "hcb-admin-mcp"
    NAME = "HCB Admin MCP"
    TOKEN_TTL = 8.hours

    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 [::1]].freeze

    ALLOWED_REDIRECT_HOSTS = %w[
      claude.ai
      chatgpt.com
      chat.openai.com
      cursor.com
      vscode.dev
    ].freeze

    ALLOWED_CUSTOM_SCHEMES = %w[
      claude
      cursor
      vscode
      vscode-insiders
      zed
      windsurf
      raycast
    ].freeze

    module_function

    def find_or_create!
      Doorkeeper::Application.create_with(
        name: NAME,
        # Doorkeeper requires a redirect_uri; allowed_redirect_uri? enforces the real allowlist.
        redirect_uri: "http://localhost/",
        scopes: AdminMcpController::SCOPES.join(" "),
        confidential: false,
        owner: User.system_user
      ).find_or_create_by!(uid: UID)
    rescue ActiveRecord::RecordNotUnique
      retry
    end

    def allowed_redirect_uri?(value)
      uri = URI.parse(value.to_s)
      return false if uri.scheme.blank? || uri.fragment || uri.userinfo

      scheme = uri.scheme.downcase
      case scheme
      when "http" then loopback?(uri)
      when "https" then uri.host.present? && ALLOWED_REDIRECT_HOSTS.include?(uri.host.downcase)
      else ALLOWED_CUSTOM_SCHEMES.include?(scheme)
      end
    rescue URI::InvalidURIError
      false
    end

    def loopback?(uri)
      uri.scheme&.downcase == "http" && LOOPBACK_HOSTS.include?(uri.host)
    end

  end
end
