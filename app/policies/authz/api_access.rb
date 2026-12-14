# frozen_string_literal: true

module Authz
  # What a v4 API token adds to the user's own access. Nil on the web.
  ApiAccess = Data.define(:token, :resource) do
    # `admin:read` / `admin:write` grant staff access across the whole API.
    # `admin:<resource>:read` / `admin:<resource>:write` grant it for one
    # resource. Both are checked independently of the `restricted` scope.
    def admin_scope?(level)
      scopes = token&.scopes || []
      scopes.include?("admin:#{level}") || (resource.present? && scopes.include?("admin:#{resource}:#{level}"))
    end
  end
end
