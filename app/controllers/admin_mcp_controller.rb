# frozen_string_literal: true

class AdminMcpController < ActionController::API
  before_action :authenticate!

  def handle
    server = AdminMcp::Server.build(connection: @connection)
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

  private

  def authenticate!
    raw_token = request.authorization&.match(/\ABearer +([^\s]+)\z/i)&.[](1)
    @connection = AdminMcp::Connection.authenticate(raw_token)

    unless @connection
      response.headers["WWW-Authenticate"] = "Bearer"
      return render json: { error: "invalid_token" }, status: :unauthorized
    end

    @connection.touch(:last_used_at)
  end

end
