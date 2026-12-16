# frozen_string_literal: true

class PunditLegacy::Referral::ProgramPolicy < ::ApplicationPolicy
  def create?
    user.auditor?
  end

end
