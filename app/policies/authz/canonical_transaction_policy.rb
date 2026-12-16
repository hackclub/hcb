# frozen_string_literal: true

class Authz::CanonicalTransactionPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read) || teammember?
  def set_category? = staff?(:write)
  def waive_fee? = staff?(:write)
  def unwaive_fee? = staff?(:write)

  private

  # Direct positions only, not roles: an ancestor org's team isn't counted.
  def teammember? = record&.event&.users&.include?(user)

end
