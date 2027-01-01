# frozen_string_literal: true

module Authz
  # What an API token allows. Nil on the web, and for a v5 request with no token.
  ApiAccess = Data.define(:token, :resource) do
    # The v5 approval behind the token. Nil for a v4 token.
    def authorization = token&.api_authorization

    # A refreshed token can have been given fewer scopes than the user approved.
    def scopes = authorization ? authorization.scope_list & token.scopes.to_a : (token&.scopes.to_a || [])

    # Whether the token holds an ordinary v5 scope. Writing includes reading.
    #
    # Policies never call this: a rule says what the person may do, and the v5
    # controllers check scopes on top. Fields with a `scope:` are the exception.
    def scope?(name)
      return true if name == :none || scopes.include?(name)

      resource_name, level = name.split(":")
      level == "read" && scopes.include?("#{resource_name}:write")
    end

    # `admin:<level>` everywhere, or `admin:<resource>:<level>` for one resource.
    # v5 policies name their own resource; v4 controllers pass theirs as `resource`.
    def admin_scope?(level, policy_resource = nil)
      name = (policy_resource if authorization) || resource
      scopes.include?("admin:#{level}") || (name.present? && scopes.include?("admin:#{name}:#{level}"))
    end

    # The user may have limited the token to some of their organizations.
    def organization_limited? = authorization.present? && !authorization.all_organizations?
    def allowed_event_ids = authorization&.allowed_event_ids
    def organization_allowed?(event) = !organization_limited? || allowed_event_ids.include?(event.id)

    def payment_limit_cents = authorization&.payment_limit_cents
    def first_party? = authorization&.first_party? || false
    def requires_confirmation? = authorization&.mcp? || false
  end
end
