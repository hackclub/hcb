# frozen_string_literal: true

class EmburseTransactionPolicy < ApplicationPolicy
  def index? = staff?(:read)
  def show? = staff?(:read) || reader?
  def edit? = staff?(:write)
  def update? = staff?(:write)

  # Who may attach receipts to this record, through ReceiptablePolicy.
  def receiptable_upload?
    user&.admin? || OrganizerPosition.role_at_least?(user, record.event, :member)
  end

  # Who may delete a receipt attached to this record, through ReceiptPolicy.
  def receipt_destroy?
    OrganizerPosition.role_at_least?(user, record.event, :member)
  end

end
