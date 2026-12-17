# frozen_string_literal: true

class CanonicalTransactionPolicy < ApplicationPolicy
  def show? = staff?(:read) || teammember?
  def set_category? = staff?(:write)
  def waive_fee? = staff?(:write)
  def unwaive_fee? = staff?(:write)

  # Who may attach receipts to this record, through ReceiptablePolicy.
  def receiptable_upload? = staff?(:write) || member?

  # Who may delete a receipt attached to this record, through ReceiptPolicy.
  def receipt_destroy? = member?

  private

  # Direct positions only, not roles: an ancestor org's team isn't counted.
  def teammember? = record&.event&.users&.include?(user)

end
