# frozen_string_literal: true

module Authz
  class ApplicationPolicy < Authz::Base
    authorize :user, allow_nil: true
    # Authz::ApiAccess in v4, nil on the web.
    authorize :api, optional: true

    # So `allowed_to?` inside a rule looks in Authz too.
    def authorization_namespace = Authz
    def authorization_strict_namespace = true

    private

    # :read is auditors and admins, :write is admins. v4 ignores "pretend not
    # to be admin" and needs the matching token scope, like ApiAdminContext.
    def staff?(access)
      raise ArgumentError, access unless access.in?(%i[read write])
      return false if user.nil?

      has_role = access == :write ? user.admin?(override_pretend: api.present?) : user.auditor?(override_pretend: api.present?)
      has_role && (api.nil? || api.admin_scope?(access))
    end

    # Admins hold every role, as in OrganizerPosition.role_at_least?.
    def reader?(event = membership_event) = staff?(:write) || Membership.role_at_least?(user, event, :reader)
    def member?(event = membership_event) = staff?(:write) || Membership.role_at_least?(user, event, :member)
    def manager?(event = membership_event) = staff?(:write) || Membership.role_at_least?(user, event, :manager)

    def membership_event = record.event

  end
end
