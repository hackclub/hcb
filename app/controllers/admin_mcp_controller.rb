# frozen_string_literal: true

# Serves HCB's separate Admin MCP server (see AdminMcpService::Server) at /admin/mcp
# over the stateless Streamable HTTP transport.
#
# Isolated from both the user-facing /mcp server and /api/v4: it only accepts
# OAuth tokens issued to hcb-admin-mcp with an admin_mcp:* scope for an active,
# unlocked auditor/admin.
class AdminMcpController < ActionController::API
  include ActionController::HttpAuthentication::Token::ControllerMethods
  include PublicActivity::StoreController

  READ_SCOPE = "admin_mcp:read"
  SCOPES = [READ_SCOPE].freeze

  attr_reader :current_user, :current_token

  before_action :authenticate!
  before_action :set_paper_trail_whodunnit

  def handle
    server = AdminMcpService::Server.build(user: current_user, token: current_token)

    transport = MCP::Server::Transports::StreamableHTTPTransport.new(
      server,
      stateless: true,
      enable_json_response: true,
      serve_subscriptions_listen: false,
      dns_rebinding_protection: false
    )

    status, headers, body = transport.handle_request(request)

    self.status = status
    response.headers.merge!(headers)
    self.response_body = body
  end

  # Single authorization gate shared by AdminMcpController and AdminMcpService::Context.
  # Mirrors ApiAdminContext / Authz::ApiAccess by ignoring pretend_is_not_admin for API tokens.
  def self.usable_token?(token, required_scope: nil)
    return false unless token.present? && token.accessible? && token.admin_mcp?
    return false unless token.application&.uid == AdminMcpService::OauthApplication::UID
    return false if required_scope && !token.scopes.include?(required_scope)

    user = token.user
    user.present? && !user.locked? && user.auditor?(override_pretend: true)
  end

  private

  def authenticate!
    token = authenticate_with_http_token { |t, _options| ApiToken.find_by(token: t) }

    unless self.class.usable_token?(token)
      response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{admin_mcp_protected_resource_metadata_url}", scope="#{READ_SCOPE}")
      return render json: { error: "invalid_token" }, status: :unauthorized
    end

    @current_token = token
    @current_user = token.user
    token.touch_last_used_at
  end

  def info_for_paper_trail
    { api_token_id: current_token&.id }
  end

end
