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

    # The same Pundit user the v4 API authorizes with. MCP tokens never carry
    # the admin scopes, so admins act as regular users here.
    def pundit_user
      @pundit_user ||= ApiAdminContext.new(user, token)
    end

    def authorize!(record, query, policy_class: nil)
      Pundit.authorize(pundit_user, record, query, policy_class:)
    end


  end
end
