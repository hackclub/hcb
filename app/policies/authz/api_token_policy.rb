# frozen_string_literal: true

class Authz::ApiTokenPolicy < Authz::ApplicationPolicy
  def make_eternal? = staff?(:write)

end
