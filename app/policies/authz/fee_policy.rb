# frozen_string_literal: true

class Authz::FeePolicy < Authz::ApplicationPolicy
  def create? = staff?(:write)

end
