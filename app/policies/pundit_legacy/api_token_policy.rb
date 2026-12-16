# frozen_string_literal: true

class PunditLegacy::ApiTokenPolicy < ::ApplicationPolicy
  def make_eternal?
    user&.admin?
  end

end
