# frozen_string_literal: true

class CanonicalPendingTransactionPolicy < ApplicationPolicy
  def show? = staff?(:read) || reader?
  def update? = staff?(:write) || reader?
  def set_category? = staff?(:write)

end
