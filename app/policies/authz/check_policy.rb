# frozen_string_literal: true

class Authz::CheckPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read)

end
