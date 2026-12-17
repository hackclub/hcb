# frozen_string_literal: true

class EmburseTransactionPolicy < ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read) || reader?
  def edit? = staff?(:write)
  def update? = staff?(:write)

end
