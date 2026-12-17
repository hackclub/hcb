# frozen_string_literal: true

class EmburseCardPolicy < ApplicationPolicy
  def index? = staff?(:read)
  def show? = reader? || staff?(:read)

end
