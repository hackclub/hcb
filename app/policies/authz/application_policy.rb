# frozen_string_literal: true

module Authz
  class ApplicationPolicy < Authz::Base
    authorize :user, allow_nil: true
    # What the v4 API token allows (Authz::ApiAccess). Nil on the web.
    authorize :api, optional: true

    # Rules that ask other policies (`allowed_to?(:show?, event)`) find them in
    # Authz too, not only the controller's own checks.
    def authorization_namespace = Authz
    def authorization_strict_namespace = true

    private

    # Staff access: :read is auditors and admins, :write is admins. On the web
    # it honours "pretend not to be admin". In the v4 API it ignores that and
    # needs a token with the matching admin scope instead, as ApiAdminContext
    # does for Pundit policies.
    def staff?(access)
      return false if user.nil?

      level = { read: "read", write: "write" }.fetch(access)
      has_role = access == :write ? user.admin?(override_pretend: api.present?) : user.auditor?(override_pretend: api.present?)
      has_role && (api.nil? || api.admin_scope?(level))
    end

    # Org roles, as OrganizerPosition.role_at_least? answers them today:
    # admins hold every role. That admin shortcut goes behind a flag later;
    # Authz::Membership itself has no shortcut.
    def reader?(event = membership_event) = staff?(:write) || Membership.role_at_least?(user, event, :reader)
    def member?(event = membership_event) = staff?(:write) || Membership.role_at_least?(user, event, :member)
    def manager?(event = membership_event) = staff?(:write) || Membership.role_at_least?(user, event, :manager)

    # The org whose membership counts for this record. Override where it isn't
    # `record.event`.
    def membership_event = record.event

  end
end
