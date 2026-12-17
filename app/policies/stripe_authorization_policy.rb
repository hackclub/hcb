# frozen_string_literal: true

class StripeAuthorizationPolicy < ApplicationPolicy
  # Who may attach receipts to this record, through ReceiptablePolicy.
  def receiptable_upload? = staff?(:write) || member?

  # Who may delete a receipt attached to this record, through ReceiptPolicy.
  def receipt_destroy? = member?

end
