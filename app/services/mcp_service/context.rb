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
      authz.authorize!(record, to: query, with:)
    end

    # The same check as authorize!, for a part of a result that's only shown
    # to some users, so a tool can leave it out instead of failing.
    def allowed_to?(record, query, with: nil)
      authz.allowed_to?(query, record, with:)
    end

    # The same scoping the v4 API applies to a relation (e.g. leaving out
    # admin-only comments), through the record's policy's relation scope.
    def authorized_scope(relation, with: nil)
      authz.authorized_scope(relation, with:)
    end

    private

    def authz
      Authz.for(user, api: Authz::ApiAccess.new(token:, resource: nil))
    end

  end
end
