# frozen_string_literal: true

class ApplicationPolicy < Authz::Base
  authorize :user, allow_nil: true
  # Authz::ApiAccess in v4, nil on the web.
  authorize :api, optional: true

  # `allowed_to?` inside a rule looks up top-level policies, even from an
  # Api::V3 policy.
  def authorization_namespace = nil
  def authorization_strict_namespace = true

  # Shadow mode for Authz::AdminShortcut.
  def apply_r(rule)
    Authz::AdminShortcut.shadow_rule("#{self.class.name}##{rule}", user:, record:) { super(rule) }
  end

  private

  # :read is auditors and admins, :write is admins. v4 ignores "pretend not
  # to be admin" and needs the matching token scope, like ApiAdminContext.
  def staff?(access)
    raise ArgumentError, access unless access.in?(%i[read write])
    return false if user.nil?

    has_role = access == :write ? user.admin?(override_pretend: api.present?) : user.auditor?(override_pretend: api.present?)
    has_role && (api.nil? || api.admin_scope?(access))
  end

  # Admins hold every role, as in OrganizerPosition.role_at_least?, which
  # also answers false when there's no org, even for admins.
  #
  # FOR NOW, while policies convert 1:1 from Pundit. Authz::AdminShortcut's
  # flag takes admins out of role checks (rules ask staff? themselves), and
  # the no-org guard goes once it's on for everyone.
  def reader?(event = membership_event) = role?(event, :reader)
  def member?(event = membership_event) = role?(event, :member)
  def manager?(event = membership_event) = role?(event, :manager)

  def role?(event, role)
    event.present? && (Authz::Membership.role_at_least?(user, event, role) ||
      Authz::AdminShortcut.grants?(user, event:, role:) { staff?(:write) })
  end

  def membership_event = record.event

  # The user for model methods that check staff themselves (Event#visible_subevents
  # asks auditor?). In v4 that's an ApiAdminContext, whose staff checks need the
  # token's admin scopes.
  #
  # FOR NOW, like the no-org guard: goes when those methods take staff? instead.
  def scoped_user = user && api ? ::ApiAdminContext.new(user, api.token, resource: api.resource) : user

end
