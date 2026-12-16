# frozen_string_literal: true

class PunditLegacy::ContractPolicy < ::ApplicationPolicy
  def create?
    user&.admin?
  end

  def void?
    user&.admin?
  end

  def reissue?
    user&.admin?
  end

end
