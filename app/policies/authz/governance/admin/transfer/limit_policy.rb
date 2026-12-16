# frozen_string_literal: true

class Authz::Governance::Admin::Transfer::LimitPolicy < Authz::ApplicationPolicy
  # Mirrors `superadmin_signed_in?`: an admin impersonating a superadmin
  # must not inherit the ability to change transfer limits.
  def update? = user&.superadmin? && !Current.session&.impersonated?
  alias_rule :grant_boost?, :revoke_boost?, to: :update?
  def history? = staff?(:write)

end
