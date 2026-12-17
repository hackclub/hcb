# frozen_string_literal: true

class CanonicalPendingTransactionPolicy < ApplicationPolicy
  def show? = staff?(:read) || teammember?
  def update? = staff?(:write) || teammember?
  def set_category? = staff?(:write)

  # Members rename a card charge's memo in place; others get a link to it.
  alias_rule :rename_memo?, to: :admin_or_member?

  # Attributes an update may set: whether it's fronted and whether its fee is
  # waived, for admins. Asked about the pending transaction.
  def permitted_attributes
    staff?(:write) ? [:fronted, :fee_waived] : []
  end

  private

  # Direct positions only, not roles: an ancestor org's team isn't counted.
  def teammember? = record&.event&.users&.include?(user)

end
