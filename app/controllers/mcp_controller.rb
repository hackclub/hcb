# frozen_string_literal: true

# Serves HCB's MCP servers (see McpService::Server) at /mcp and /mcp/blazer over
# the stateless Streamable HTTP transport. They're separate from the v4 API:
# /mcp only accepts "mcp" tokens, /mcp/blazer only accepts "mcp:blazer" tokens
# for users with Blazer access, and the v4 API refuses both.
class McpController < ActionController::API
  include ActionController::HttpAuthentication::Token::ControllerMethods
  include PublicActivity::StoreController

  SCOPE = "mcp"
  BLAZER_SCOPE = "mcp:blazer"
  SCOPES = [SCOPE, BLAZER_SCOPE].freeze

  attr_reader :current_user, :current_token

  before_action :authenticate!
  before_action :require_blazer_access!, only: :blazer
  before_action :set_paper_trail_whodunnit

  def handle
    serve(McpService::Server.build(user: current_user, token: current_token))
  end

  def blazer
    serve(McpService::Server.build_blazer(user: current_user, token: current_token))
  end

  # Whether `token` may act through an MCP server for `scope`. McpReceiptsController
  # checks the same (with the default "mcp" scope) for the token an upload URL was made for.
  def self.usable_token?(token, scope: SCOPE)
    token.present? && token.accessible? && token.scopes.include?(scope) && !token.user.locked?
  end

  private

  def serve(server)
    transport = MCP::Server::Transports::StreamableHTTPTransport.new(
      server,
      # A fresh transport per request can't hold sessions or open SSE streams.
      stateless: true,
      enable_json_response: true,
      serve_subscriptions_listen: false,
      # That check guards servers bound to localhost from DNS rebinding.
      # This endpoint is public and requires a bearer token, so it doesn't apply.
      dns_rebinding_protection: false
    )

    status, headers, body = transport.handle_request(request)

    self.status = status
    response.headers.merge!(headers)
    self.response_body = body
  end

  def blazer_action?
    action_name == "blazer"
  end

  def authenticate!
    scope = blazer_action? ? BLAZER_SCOPE : SCOPE
    metadata_url = blazer_action? ? mcp_blazer_protected_resource_metadata_url : mcp_protected_resource_metadata_url
    token = authenticate_with_http_token { |t, _options| ApiToken.find_by(token: t) }

    unless self.class.usable_token?(token, scope:)
      # Points MCP clients at the metadata that tells them how to sign in.
      response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{metadata_url}", scope="#{scope}")
      return render json: { error: "invalid_token" }, status: :unauthorized
    end

    @current_token = token
    @current_user = token.user
    token.touch_last_used_at
  end

  def require_blazer_access!
    return if current_user.auditor?(override_pretend: true)

    render json: { error: "forbidden" }, status: :forbidden
  end

  def info_for_paper_trail
    { api_token_id: current_token&.id }
  end

end
