# frozen_string_literal: true

class User
  class ReceiptEmailMailerPreview < ActionMailer::Preview
    def verification
      user = User.first || User.new(email: "admin@bank.engineering", full_name: "Stagey McStageface")
      receipt_email = User::ReceiptEmail.new(
        user:,
        email: "stagey.work@example.org",
        verification_token: "preview-verification-token"
      )
      User::ReceiptEmailMailer.with(receipt_email:).verification
    end

  end

end
