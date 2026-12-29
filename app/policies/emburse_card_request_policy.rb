# frozen_string_literal: true

class EmburseCardRequestPolicy < ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read)
  def export? = staff?(:read)

end
