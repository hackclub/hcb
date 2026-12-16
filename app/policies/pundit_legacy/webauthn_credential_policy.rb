# frozen_string_literal: true

class PunditLegacy::WebauthnCredentialPolicy < ::ApplicationPolicy
  def destroy?
    user.admin? || record.user == user
  end

end
