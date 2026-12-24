# frozen_string_literal: true

class CanonicalTransactionPolicy < ApplicationPolicy
  def show? = staff?(:read) || teammember?
  def set_category? = staff?(:write)
  def waive_fee? = staff?(:write)
  def unwaive_fee? = staff?(:write)

  alias_rule :view_verification_deposits?, to: :auditor_or_reader?
  # Members rename a card charge's memo in place; others get a link to it.
  alias_rule :rename_memo?, to: :admin_or_member?

  private

  # Direct positions only, not roles: an ancestor org's team isn't counted. Nor
  # is a member shut out for not enabling two-factor authentication.
  def teammember? = record&.event&.users&.include?(user) && !record.event.two_factor_authentication_overdue_for?(user)

end
