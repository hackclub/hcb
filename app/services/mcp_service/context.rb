# frozen_string_literal: true

module McpService
  # Who an MCP request is acting as. Built by McpController from the request's
  # token and handed to every tool through `server_context`.
  class Context
    attr_reader :user, :token

    def initialize(user:, token:)
      @user = user
      @token = token
    end

    # The same user and token access the v4 API authorizes with. MCP tokens
    # never carry the admin scopes, so admins act as regular users here.
    def authorize!(record, query, with: nil)
      Authz.for(user, api: Authz::ApiAccess.new(token:, resource: nil)).authorize!(record, to: query, with:)
    end

  end
end
