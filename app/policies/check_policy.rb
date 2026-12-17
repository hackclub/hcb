# frozen_string_literal: true

class CheckPolicy < ApplicationPolicy
  def show? = staff?(:read)

end
