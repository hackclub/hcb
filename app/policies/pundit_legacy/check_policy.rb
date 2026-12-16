# frozen_string_literal: true

class PunditLegacy::CheckPolicy < ::ApplicationPolicy
  def show?
    user&.auditor?
  end

end
