# frozen_string_literal: true

module InvoiceService
  class Refund
    def initialize(invoice_id:, amount:, reason: nil, refunded_by: nil)
      @invoice_id = invoice_id
      @amount = amount
      @reason = reason
      @refunded_by = refunded_by
    end

    def run
      raise ArgumentError, "the invoice must have settled" unless invoice.canonical_transactions.any?
      raise ArgumentError, "the invoice has already been refunded" if invoice.refunded_v2?

      ActiveRecord::Base.transaction do

        # 1. Un-front all pending transaction associated with this invoice
        invoice.canonical_pending_transactions.find_each { |cpt| cpt.update(fronted: false) }

        # 2. Process remotely
        ::StripeService::Refund.create(charge: stripe_charge_id, amount: @amount, reason: @reason)

        # 3. Create top-up on Stripe. Located in `StripeController#handle_charge_refunded`

        # 4. Mark the invoice as refunded

        invoice.mark_refunded!(@refunded_by, @amount)
      end
    end

    private

    def invoice
      @invoice ||= ::Invoice.find(@invoice_id)
    end

    def stripe_charge_id
      invoice.stripe_charge_id
    end

    def stripe_invoice_id
      invoice.stripe_invoice_id
    end

  end
end
