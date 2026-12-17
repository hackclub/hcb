# frozen_string_literal: true

module AdminMcpService
  # Who an Admin MCP request is acting as, passed to tools through `server_context`.
  class Context
    attr_reader :user, :token

    def initialize(user:, token:)
      @user = user
      @token = token
    end

    def authorized?(scope = AdminMcpController::READ_SCOPE)
      AdminMcpController.usable_token?(token, required_scope: scope) && token.user_id == user&.id
    end

    def authorize!(scope = AdminMcpController::READ_SCOPE)
      raise Authz::Forbidden unless authorized?(scope)
    end

  end
end
