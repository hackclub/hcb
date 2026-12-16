# frozen_string_literal: true

class PunditLegacy::FeePolicy < ::ApplicationPolicy
  def create?
    user&.admin?
  end

end
