# frozen_string_literal: true

class ReceiptPolicy < ApplicationPolicy
  def destroy?
    return false if record.nil?
    return true if staff?(:write)

    # the receipt is in receipt bin.
    if record.receiptable.nil?
      return uploader?
    end

    # the receipt is on a reimbursement report. people making reports may not be in the organization.
    if record.receiptable.is_a?(Reimbursement::Expense)
      return (record.receiptable.report.user == user || manager?(record.receiptable.event)) && unlocked?
    end

    # any members of events should be able to modify receipts.
    event = receiptable_event
    if event
      return member?(event) && unlocked?
    end

    false
  end

  def link? = record.receiptable.nil? && uploader?
  def reverse? = uploader? && unlocked?
  # Asked with Receipt: picking CSV files on the upload form. Receipt checks
  # on create that a CSV comes from an auditor.
  alias_rule :attach_csv?, to: :auditor?

  private

  # Anonymous uploads have no user, so signed-out people would match them.
  def uploader? = user.present? && record.user == user

  # Ledger::Item deliberately has no generic `event` method (it can be mapped
  # onto more than one ledger), so resolve its event the same way
  # Ledger::ItemPolicy does instead of assuming a single association.
  def receiptable_event
    receiptable = record.receiptable
    if receiptable.is_a?(::Ledger::Item)
      receiptable.primary_ledger&.event || receiptable.primary_ledger&.card_grant&.event
    else
      receiptable.event
    end
  end

  # Expenses lock once their report has been submitted, and contractor
  # invoices once they've been reviewed.
  def unlocked? = !record&.receiptable.try(:locked?)

end
