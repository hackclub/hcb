# frozen_string_literal: true

module Authz
  # What a v4 API token allows. Nil on the web.
  ApiAccess = Data.define(:token, :resource) do
    # `admin:<level>` everywhere, or `admin:<resource>:<level>` for one resource.
    def admin_scope?(level)
      scopes = token&.scopes || []
      scopes.include?("admin:#{level}") || (resource.present? && scopes.include?("admin:#{resource}:#{level}"))
    end
  end
end
