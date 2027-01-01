# frozen_string_literal: true

class PaymentMailerPreview < ActionMailer::Preview
  def missing_legal_entity
    PaymentMailer.with(payment: Payment.last).missing_legal_entity
  end

  def missing_payout_method
    PaymentMailer.with(payment: Payment.last).missing_payout_method
  end

end
