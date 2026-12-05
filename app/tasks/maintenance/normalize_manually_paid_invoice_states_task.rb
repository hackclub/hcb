# frozen_string_literal: true

module Maintenance
  # Some manually marked as paid invoices aren't `paid_v2`, the state
  # InvoiceService::MarkPaid gives them (https://github.com/hackclub/hcb/issues/12319):
  # - `deposited_v2`: no code transitions to it, so `Invoice.unpaid` counts
  #   these as unpaid.
  # - `void_v2`: from the 2021 backfill that copied Stripe's status into
  #   `aasm_state`. These count as voided and their ledger items as canceled.
  # Moving them to `paid_v2` also lets `mark_deposited` (paid_v2 -> deposited_v2)
  # migrate them later.
  class NormalizeManuallyPaidInvoiceStatesTask < MaintenanceTasks::Task
    def collection
      Invoice.where.not(manually_marked_as_paid_at: nil).where(aasm_state: %w[deposited_v2 void_v2])
    end

    def process(invoice)
      invoice.update_columns(aasm_state: "paid_v2", void_v2_at: nil)
      invoice.ledger_item&.refresh!
    end

  end
end
