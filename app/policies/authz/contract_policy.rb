# frozen_string_literal: true

class Authz::ContractPolicy < Authz::ApplicationPolicy
  def create? = staff?(:write)
  def void? = staff?(:write)
  def reissue? = staff?(:write)

end
