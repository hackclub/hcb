# frozen_string_literal: true

class Authz::Contract::PartyPolicy < Authz::ApplicationPolicy
  def show?
    if record.user.present?
      return true if record.role == "hcb" && staff?(:write)

      return record.user == user
    end

    true
  end

  alias_rule :completed?, to: :show?
  def resend? = staff?(:write)

end
