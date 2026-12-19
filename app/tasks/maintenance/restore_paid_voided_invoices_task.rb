# frozen_string_literal: true

module Maintenance
  # Some `void_v2` invoices were paid through Stripe: they have an InvoicePayout,
  # and Stripe can't void a paid invoice
  # (https://github.com/hackclub/hcb/issues/12319). Most likely they come from
  # the 2021 backfill that copied Stripe's status into `aasm_state`. They count
  # as voided and their ledger items as canceled. This moves them to `paid_v2`.
  #
  # Invoices without a raw pending transaction are skipped: as `paid_v2`, the
  # nightly import would give them a new fronted pending transaction. A payout
  # is required so PayoutService::Nightly doesn't create a second one.
  class RestorePaidVoidedInvoicesTask < MaintenanceTasks::Task
    def collection
      Invoice.void_v2
             .not_manually_marked_as_paid
             .where.not(payout_id: nil)
             .where.not(id: Invoice.missing_raw_pending_invoice_transaction.select(:id))
    end

    def process(invoice)
      invoice.update_columns(aasm_state: "paid_v2", void_v2_at: nil)
      invoice.ledger_item&.refresh!
    end

  end
end
