# frozen_string_literal: true

class ApiTokenPolicy < ApplicationPolicy
  def make_eternal? = staff?(:write)

end
