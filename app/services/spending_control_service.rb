# frozen_string_literal: true

module SpendingControlService
  def self.check_low_balance(spending_control, ledger_item_id:, balance_change_cents:)
    return unless balance_change_cents.negative?

    # The charge's ledger item is assigned in an after-commit hook that swallows
    # errors, so without this a missing id would skip the warning without a trace.
    if ledger_item_id.nil?
      Rails.error.unexpected("Spending control #{spending_control.id} skipped its low balance check: the charge has no ledger item")
      return
    end

    return unless spending_control.transactions.exists?(ledger_item_id)

    balance = spending_control.balance_cents
    previous_balance = balance - balance_change_cents

    # These emails could get repetitive quickly if a user has a low spending balance and is only spending small amounts
    # So the $25 threshold is only taken into account when crossed for the first time
    if (previous_balance > 25_00 && balance <= 25_00) || balance <= previous_balance / 10
      OrganizerPosition::Spending::ControlsMailer.with(control: spending_control).low_balance_warning.deliver_later
    end
  end
end
