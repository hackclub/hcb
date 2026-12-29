# frozen_string_literal: true

# Serves the Admin MCP ("Plan Mode") server at /mcp/admin over Streamable HTTP.
# Requires a Doorkeeper OAuth token with the "mcp:admin" scope, an active
# (non-disconnected) AdminMcp::Connection, and an unlocked user.
class AdminMcpController < ActionController::API
  include ActionController::HttpAuthentication::Token::ControllerMethods
  include PublicActivity::StoreController

  SCOPE = "mcp:admin"

  attr_reader :current_user, :current_token, :current_connection

  before_action :authenticate!
  before_action :set_paper_trail_whodunnit

  def handle
    trace_id = request.headers["X-MCP-Trace-Id"].presence || request.headers["Mcp-Session-Id"].presence
    server = AdminMcpService::Server.build(
      user: current_user,
      token: current_token,
      connection: current_connection,
      session_trace_id: trace_id
    )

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

  def self.usable_token?(token)
    token.present? && token.accessible? && token.admin_mcp? && !token.user.locked?
  end

  private

  def authenticate!
    token = authenticate_with_http_token { |t, _options| ApiToken.by_token(t) }

    unless self.class.usable_token?(token)
      response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{admin_mcp_protected_resource_metadata_url}", scope="#{SCOPE}")
      return render json: { error: "invalid_token", error_description: "Missing or invalid mcp:admin access token." }, status: :unauthorized
    end

    connection = AdminMcp::Connection.find_or_create_for_token!(user: token.user, token:)
    if connection.disconnected?
      response.headers["WWW-Authenticate"] = %(Bearer error="invalid_token", error_description="Agent connection has been disconnected")
      return render json: { error: "agent_disconnected", error_description: "This agent connection was disconnected in HCB." }, status: :unauthorized
    end

    @current_token = token
    @current_user = token.user
    @current_connection = connection
    token.touch_last_used_at
  end

  def info_for_paper_trail
    { api_token_id: current_token&.id }
  end

end
