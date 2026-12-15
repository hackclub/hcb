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

  # Receipts arrive as base64 inside the JSON-RPC body, which is 4/3 the file's
  # size. Leave room for the largest receipt HCB accepts plus the envelope, so
  # an oversized file reaches upload_receipt's own size check and its message.
  MAX_REQUEST_BYTES = (Receipt::MAX_FILE_SIZE * 4 / 3) + 1.megabyte

  attr_reader :current_user, :current_token

  before_action :authenticate!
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
      dns_rebinding_protection: false,
      max_request_bytes: MAX_REQUEST_BYTES
    )

    status, headers, body = transport.handle_request(request)

    self.status = status
    response.headers.merge!(headers)
    self.response_body = body
  end

  private

  def authenticate!
    token = authenticate_with_http_token { |t, _options| ApiToken.find_by(token: t) }

    unless token&.accessible? && token.mcp? && !token.user.locked?
      # Points MCP clients at the metadata that tells them how to sign in.
      response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{mcp_protected_resource_metadata_url}", scope="#{SCOPE}")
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
