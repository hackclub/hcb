# frozen_string_literal: true

module Reimbursement
  class MailboxMailer < ApplicationMailer
    include RepliesToInboundMail
    before_action { @delivery_reason = "you tried to create a reimbursement report via email." }

    def bounce_missing_user
      mail subject: @inbound_mail&.mail&.subject || "Unknown Receipt Bin inbox"
    end

    def bounce_missing_attachment
      mail subject: @inbound_mail&.mail&.subject || "Missing attachment(s)"
    end

    def bounce_success
      @report = params[:report]
      @receipts_count = params[:receipts_count]
      mail subject: @inbound_mail&.mail&.subject || "We've created your reimbursement report!"
    end

    def bounce_error
      mail subject: @inbound_mail&.mail&.subject || "An unknown error occurred"
    end


  end
end
