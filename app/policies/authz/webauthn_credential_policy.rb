# frozen_string_literal: true

class Authz::WebauthnCredentialPolicy < Authz::ApplicationPolicy
  # Pundit's `user.admin?` raised for a signed-out visitor. Deny instead.
  def destroy? = staff?(:write) || (user.present? && record.user == user)

end
