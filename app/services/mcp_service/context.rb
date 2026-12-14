# frozen_string_literal: true

module McpService
  # Who an MCP request is acting as. Built by Api::V4::McpController from the
  # request's API token and handed to every tool through `server_context`.
  class Context
    attr_reader :user, :token

    def initialize(user:, token:)
      @user = user
      @token = token
    end

    # The same Pundit user the v4 API authorizes with.
    def pundit_user
      @pundit_user ||= ApiAdminContext.new(user, token)
    end

    def authorize!(record, query, policy_class: nil)
      Pundit.authorize(pundit_user, record, query, policy_class:)
    end

    def policy(record)
      Pundit.policy!(pundit_user, record)
    end

    # Mirrors Api::V4::ApplicationController#check_restricted_scopes!: only
    # tokens carrying the "restricted" scope are limited to the scopes they hold.
    def scope?(scope)
      scopes = token&.scopes || []
      return true unless scopes.include?("restricted")

      scopes.include?(scope)
    end

    def require_scope!(scope)
      raise Pundit::NotAuthorizedError, "This token is missing the #{scope} scope" unless scope?(scope)
    end

  end
end
