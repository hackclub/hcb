# frozen_string_literal: true

class DonationMailer < ApplicationMailer
  # Raised in place of sending a receipt without its PDF, when the caller asked to retry (see receipt_pdf).
  class ReceiptPdfUnavailable < StandardError; end

  self.delivery_job = DeliveryJob

  before_action :set_donation
  before_action :set_emails, except: [:donor_receipt, :refunded]

  def donor_receipt
    @initial_recurring_donation = @donation.initial_recurring_donation? && !@donation.recurring_donation&.migrated_from_legacy_stripe_account?

    pdf = receipt_pdf
    @receipt_attached = pdf.present?
    attachments[receipt_filename] = { mime_type: "application/pdf", content: pdf } if @receipt_attached

    mail to: @donation.email, reply_to: @donation.event.donation_reply_to_email.presence, subject: if @donation.recurring?
                                                                                                     "Receipt for your #{@donation.tax_deductible ? "donation" : "payment"} to #{@donation.event.name} — #{@donation.receipt_month}"
                                                                                                   else
                                                                                                     "Receipt for your #{@donation.tax_deductible ? "donation" : "payment"} to #{@donation.event.name}"
                                                                                                   end
  end

  def first_donation_notification
    mail to: @emails, subject: "Congrats on receiving your first donation for #{@donation.event.name}! 🎉", reply_to: @donation.email
  end

  def notification
    mail to: @emails, subject: "You've received a donation for #{@donation.event.name}! 🎉", reply_to: @donation.email
  end

  def refunded
    mail to: params[:requested_by].email, subject: "Your request to refund a donation from #{@donation.name} to #{@donation.event.name} was processed."
  end

  private

  def set_donation
    @donation = params[:donation]
  end

  def set_emails
    @emails = @donation.event.organizer_contact_emails
  end

  def receipt_pdf
    html = ApplicationController.render(template: "donations/receipt", formats: :pdf, layout: false, assigns: { donation: @donation })
    CloudflareBrowserRun.pdf(html, fit_to_one_page: true)
  rescue => e
    # The PDF renderer is remote and its failures usually pass, so with retry_pdf the email waits
    # for DeliveryJob to try again. Without it, or for any other failure, the email goes out alone.
    raise ReceiptPdfUnavailable if params[:retry_pdf] && e.is_a?(Faraday::Error)

    Rails.error.report(e, context: { donation_id: @donation.id })
    nil
  end

  def receipt_filename
    receipt_kind = @donation.tax_deductible ? "donation" : "payment"
    "hack-club-#{receipt_kind}-receipt-#{@donation.event.slug}-#{@donation.public_id}.pdf"
  end

end
