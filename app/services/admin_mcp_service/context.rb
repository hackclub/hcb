# frozen_string_literal: true

module AdminMcpService
  # Request execution context for /mcp/admin.
  #
  # Key invariants:
  # - Mirrors the user's real HCB web dashboard role (R1, R3) via ActionPolicy `Authz.for(effective_user)`
  #   with `api: nil` and `user_session: nil` (so `pretend_is_not_admin` is ALWAYS respected and
  #   `superadmin?` fails closed per A15).
  # - R8 ("pretend not to be an admin"): active whenever EITHER `user.pretend_is_not_admin?` OR
  #   `connection.pretend_is_not_admin?` is true. Uses an in-memory readonly User copy with
  #   `pretend_is_not_admin = true` and `admin_override_pretend? => false` so the admin can keep
  #   their own admin access in HCB while their agent acts strictly as a regular user.
  # - R6: enforces per-connection action policies and record scopes across both reads and actions.
  class Context
    attr_reader :real_user, :token, :connection, :session_trace_id

    def initialize(user:, token:, connection: nil, session_trace_id: nil)
      @real_user = user
      @token = token
      @connection = connection || AdminMcp::Connection.find_or_create_for_token!(user:, token:)
      @session_trace_id = session_trace_id.presence || SecureRandom.hex(8)
    end

    def pretending_not_admin?
      real_user.pretend_is_not_admin? || connection.pretend_is_not_admin?
    end

    # The User object handed to ActionPolicy and model visibility methods.
    # Always readonly so agent code can never accidentally mutate the user row.
    def effective_user
      @effective_user ||= begin
        u = User.find(real_user.id)
        if pretending_not_admin?
          u.pretend_is_not_admin = true
          u.define_singleton_method(:admin_override_pretend?) { false }
        end
        u.readonly!
        u
      end
    end

    def authz
      @authz ||= Authz.for(effective_user, api: nil, user_session: nil)
    end

    def allowed_to?(query, record, with: nil)
      return false unless connection.allows_record_scope?(record)

      authz.allowed_to?(query, record, with:)
    end

    def authorize!(record, query, with: nil)
      unless connection.allows_record_scope?(record)
        raise AdminMcpService::Errors::ScopeDenied, "Record is outside this agent connection's allowed record scope (R6)."
      end

      authz.authorize!(record, to: query, with:)
    end

    def effective_role
      return "regular_user (pretend_is_not_admin active)" if pretending_not_admin?
      return "admin" if effective_user.admin?
      return "auditor" if effective_user.auditor?

      "regular_user"
    end

    def active_sensitive_fields_for(record)
      return [] unless connection.persisted?

      AdminMcp::SensitiveGrant.active_fields_for(connection:, record:)
    end

    def base_url
      (Current.request_base_url.presence || Rails.application.routes.url_helpers.root_url).chomp("/")
    end

  end
end
