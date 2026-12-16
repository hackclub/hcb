# frozen_string_literal: true

class PunditLegacy::Referral::LinkPolicy < ::ApplicationPolicy
  def show?
    true
  end

  def create?
    user.auditor?
  end

end
