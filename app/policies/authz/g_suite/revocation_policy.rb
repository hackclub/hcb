# frozen_string_literal: true

class Authz::GSuite::RevocationPolicy < Authz::ApplicationPolicy
  def create? = staff?(:write)
  def destroy? = staff?(:write)

end
