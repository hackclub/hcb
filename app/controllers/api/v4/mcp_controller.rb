# frozen_string_literal: true

module Api
  module V4
    # Serves HCB's MCP server (see McpService::Server) over the stateless
    # Streamable HTTP transport. Clients authenticate with the same bearer tokens
    # as the rest of the v4 API.
    class McpController < ApplicationController
      # Each tool authorizes its own records with Pundit, and checks the token's
      # scope itself, since one endpoint serves tools that need different scopes.
      skip_after_action :verify_authorized
      skip_before_action :check_restricted_scopes!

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

        self.status = status
        response.headers.merge!(headers)
        self.response_body = body
      end

      private

      def authenticate!
        super
        # Tells MCP clients that this server wants a bearer token.
        response.headers["WWW-Authenticate"] = 'Bearer realm="HCB"' if performed?
      end

    end
  end
end
