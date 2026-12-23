# frozen_string_literal: true

module AdminMcp
  # The admin MCP server at /admin/mcp (see AdminMcp::Server). It works like
  # McpController, but takes only its own tokens, and each belongs to one agent.
  class ServerController < ActionController::API
    include ActionController::HttpAuthentication::Token::ControllerMethods
    include PublicActivity::StoreController

    attr_reader :current_user, :current_token

    before_action :send_people_to_settings
    before_action :authenticate!
    before_action :set_paper_trail_whodunnit

    def handle
      transport = MCP::Server::Transports::StreamableHTTPTransport.new(
        Server.build(@connection),
        # Same reasons as McpController.
        stateless: true, enable_json_response: true, serve_subscriptions_listen: false, dns_rebinding_protection: false
      )

      status, headers, body = transport.handle_request(request)

      self.status = status
      response.headers.merge!(headers)
      self.response_body = body
    end

    private

    # Someone opening the address in a browser wants to see their agents.
    def send_people_to_settings
      return unless (request.get? || request.head?) && request.authorization.blank?
      return unless request.headers["Accept"].to_s.downcase.split(",").first.to_s.strip.match?(/\Atext\/html(;|\z)/)

      response.headers["Vary"] = "Accept, Authorization"
      response.headers["Cache-Control"] = "no-store"
      redirect_to admin_mcp_connections_path
    end

    def authenticate!
      token = authenticate_with_http_token { |t, _options| ApiToken.by_token(t) }

      unless token&.accessible? && token.admin_mcp? && !token.user.locked?
        response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{admin_mcp_protected_resource_metadata_url}", scope="#{AdminMcp::SCOPE}")
        return render json: { error: "invalid_token", error_description: "Missing or invalid access token. Sign in to HCB again to reconnect this agent." }, status: :unauthorized
      end

      @current_token = token
      @current_user = token.user
      @connection = Connection.for_token!(token)
      @connection.update_columns(last_used_at: Time.current) if @connection.last_used_at.nil? || @connection.last_used_at < 1.minute.ago
      token.touch_last_used_at
    end

    def info_for_paper_trail = { api_token_id: current_token&.id }

  end
end
