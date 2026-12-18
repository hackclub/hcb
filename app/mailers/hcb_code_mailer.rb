# frozen_string_literal: true

class HcbCodeMailer < ApplicationMailer
  include RepliesToInboundMail
  before_action :set_delivery_reason

  def bounce_missing_user
    mail subject: @inbound_mail&.mail&.subject || "Unknown email address"
  end

  def bounce_missing_hcb
    mail subject: @inbound_mail&.mail&.subject || "Unknown transaction"
  end

  def bounce_missing_attachment
    mail subject: @inbound_mail&.mail&.subject || "Missing attachment(s)"
  end

  def bounce_success
    @receipts_count = params[:receipts_count]
    @renamed_to = params[:renamed_to]
    @tagged_with = params[:tagged_with]
    @reversed_pairing = params[:reversed_pairing]

    case @receipts_count
    when 0
      mail subject: @inbound_mail&.mail&.subject || "Thank you for the additional details!"
    else
      mail subject: @inbound_mail&.mail&.subject || "Thank you for your #{"receipt".pluralize(@receipts_count)}!"
    end
  end

  def bounce_error
    mail subject: @inbound_mail&.mail&.subject || "An unknown error occurred"
  end

  private

  def set_delivery_reason
    @delivery_reason = "you tried to email a receipt to an HCB transaction-specific upload address."
  end

end
