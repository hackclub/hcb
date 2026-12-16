# frozen_string_literal: true

class Authz::CanonicalPendingTransactionPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read) || teammember?
  def update? = staff?(:write) || teammember?
  def set_category? = staff?(:write)

  private

  # Direct positions only, not roles: an ancestor org's team isn't counted.
  def teammember? = record&.event&.users&.include?(user)

end
