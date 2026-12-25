# frozen_string_literal: true

module InvoiceService
  class MarkVoid
    # `log_void: false` is for manually marking an invoice as paid, which
    # voids it on Stripe but is logged as `invoice.manually_marked_paid`.
    def initialize(invoice_id:, user:, log_void: true)
      @invoice_id = invoice_id
      @user = user
      @log_void = log_void
    end

    def run
      return if invoice.paid_v2? # return if already marked paid

      Invoice.transaction do
        invoice.voided_by = @user

        invoice.mark_void!(@log_void)
        if invoice.stripe_invoice_id.present?
          invoice.close_stripe_invoice
        else
          invoice.status = :void
        end

        invoice.save!
      end
    end

    def invoice
      @invoice ||= Invoice.find(@invoice_id)
    end

  end
end
