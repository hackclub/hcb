# frozen_string_literal: true

class User
  class ReceiptEmailMailer < ApplicationMailer
    def verification
      @receipt_email = params[:receipt_email] || User::ReceiptEmail.pending.find_by(id: params[:receipt_email_id])
      return if @receipt_email.nil? || @receipt_email.verification_token.blank?

      mail to: @receipt_email.email, subject: "Verify your receipt email address for HCB"
    end

  end

end
