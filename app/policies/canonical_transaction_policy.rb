# frozen_string_literal: true

class CanonicalTransactionPolicy < ApplicationPolicy
  def show? = staff?(:read) || reader?
  def set_category? = staff?(:write)
  def waive_fee? = staff?(:write)
  def unwaive_fee? = staff?(:write)

end
