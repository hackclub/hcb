# frozen_string_literal: true

module Maintenance
  # Stores when invoices were paid, for those paid before `paid_v2_at` existed.
  # Makes one Stripe call per invoice.
  #
  # Invoices it can't fill in (ex. they no longer exist on Stripe) are logged and
  # left null, so once a run has finished these are exactly the ones left:
  #   Maintenance::BackfillInvoicePaidAtTask.collection.pluck(:id)
  class BackfillInvoicePaidAtTask < MaintenanceTasks::Task
    # Keeps the task well under Stripe's rate limit, which live traffic shares.
    CALL_INTERVAL = 0.1.seconds
    MAX_RETRIES = 5

    def collection
      Invoice.where(aasm_state: [:paid_v2, :deposited_v2, :refunded_v2], paid_v2_at: nil)
    end

    def process(invoice)
      return skip(invoice, "no Stripe invoice") if invoice.stripe_invoice_id.blank?

      paid_at = retrieve_paid_at(invoice)
      return skip(invoice, "no payment time on Stripe") if paid_at.nil?

      # Skips callbacks, versions and `updated_at`: the invoice didn't change.
      invoice.update_columns(paid_v2_at: paid_at)
    rescue Stripe::InvalidRequestError => e
      raise unless e.code == "resource_missing"

      skip(invoice, "not found on Stripe")
    end

    private

    def retrieve_paid_at(invoice)
      retries = 0

      begin
        sleep CALL_INTERVAL
        invoice.paid_at
      rescue Stripe::RateLimitError
        # Raising stops the run, and resuming it starts at this invoice.
        raise if retries >= MAX_RETRIES

        retries += 1
        sleep 2**retries
        retry
      end
    end

    def skip(invoice, reason)
      Rails.logger.warn("[#{self.class.name}] skipped invoice #{invoice.id}: #{reason}")
    end

  end
end
