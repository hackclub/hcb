# frozen_string_literal: true

# Serves HCB's MCP server (see McpService::Server) at /mcp over the stateless
# Streamable HTTP transport. It's separate from the v4 API: it only accepts
# OAuth tokens with the "mcp" scope, which MCP clients get by registering
# themselves (McpOauthController#register) and signing the user in through
# HCB's Doorkeeper. The v4 API refuses those tokens in turn.
class McpController < ActionController::API
  include ActionController::HttpAuthentication::Token::ControllerMethods
  include PublicActivity::StoreController

  SCOPE = "mcp"

  attr_reader :current_user, :current_token

  before_action :authenticate!
  before_action :end_stale_session
  before_action :set_paper_trail_whodunnit

  def handle
    server = McpService::Server.build(user: current_user, token: current_token)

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

    if request.request_parameters["method"] == "initialize" && status == 200 && JSON.parse(body.first).key?("result")
      headers["mcp-session-id"] = "#{session_id_prefix}#{SecureRandom.uuid}"
    end

    self.status = status
    response.headers.merge!(headers)
    self.response_body = body
  end

  # Whether `token` may act through the MCP server. McpReceiptsController
  # checks the same for the token an upload URL was made for.
  def self.usable_token?(token)
    token.present? && token.accessible? && token.mcp? && !token.user.locked?
  end

  private

  def authenticate!
    token = authenticate_with_http_token { |t, _options| ApiToken.find_by(token: t) }

    unless self.class.usable_token?(token)
      # Points MCP clients at the metadata that tells them how to sign in.
      response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{mcp_protected_resource_metadata_url}", scope="#{SCOPE}")
      return render json: { error: "invalid_token" }, status: :unauthorized
    end

    @current_token = token
    @current_user = token.user
    token.touch_last_used_at
  end

  # The server keeps no sessions, but the session ID handed out on initialize
  # records which tools the client was shown. Once a deploy changes them, a
  # request with an older session ID gets a 404, and the spec has the client
  # start a new session, which lists the tools again. Clients that started
  # without a session ID keep being served.
  # https://modelcontextprotocol.io/specification/2025-06-18/basic/transports#session-management
  def end_stale_session
    session_id = request.headers["Mcp-Session-Id"]
    return if session_id.nil? || session_id.start_with?(session_id_prefix)

    render json: { jsonrpc: "2.0", error: { code: JsonRpcHandler::ErrorCode::INVALID_REQUEST, message: "Session not found" } }, status: :not_found
  end

  def session_id_prefix
    "#{McpService::Server::FINGERPRINT}-"
  end

  def info_for_paper_trail
    { api_token_id: current_token&.id }
  end

end
