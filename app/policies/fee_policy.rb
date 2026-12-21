# frozen_string_literal: true

class FeePolicy < ApplicationPolicy
  def create? = staff?(:write)

end
