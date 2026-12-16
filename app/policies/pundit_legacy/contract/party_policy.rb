# frozen_string_literal: true

class PunditLegacy::Contract::PartyPolicy < ::ApplicationPolicy
  def show?
    if record.user.present?
      return true if record.role == "hcb" && user&.admin?

      return record.user == user
    end

    true
  end

  def resend?
    user&.admin?
  end

  alias_method :completed?, :show?

end
