# frozen_string_literal: true

class ReceiptBinMailer < ApplicationMailer
  include RepliesToInboundMail
  before_action { @delivery_reason = "you tried to email a receipt to an HCB user's receipt bin." }

  def bounce_missing_user
    mail subject: @inbound_mail&.mail&.subject || "Unknown Receipt Bin inbox"
  end

  def bounce_missing_attachment
    mail subject: @inbound_mail&.mail&.subject || "Missing attachment(s)"
  end

  def bounce_success
    @receipts_count = params[:receipts_count]
    @paired_ledger_items = params[:paired_ledger_items]
    mail subject: @inbound_mail&.mail&.subject || "Thank you for your #{"receipt".pluralize(@receipts_count)}!"
  end

  def bounce_error
    mail subject: @inbound_mail&.mail&.subject || "An unknown error occurred"
  end

end
