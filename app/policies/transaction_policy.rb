# frozen_string_literal: true

class TransactionPolicy < ApplicationPolicy
  def index? = staff?(:read)

  # removing is_public check due to https://github.com/hackclub/hcb/issues/675
  def show? = staff?(:read) || reader?
  def edit? = member?
  def update? = member?

  # Who may attach receipts to this record, through ReceiptablePolicy.
  def receiptable_upload? = staff?(:write) || member?

  # Who may delete a receipt attached to this record, through ReceiptPolicy.
  def receipt_destroy? = member?

  private

  def membership_event = record&.event

end
