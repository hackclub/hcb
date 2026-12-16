# frozen_string_literal: true

class Authz::WebauthnCredentialPolicy < Authz::ApplicationPolicy
  def destroy? = staff?(:write) || (user.present? && record.user == user)

end
