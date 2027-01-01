# frozen_string_literal: true

class PaymentMailerPreview < ActionMailer::Preview
  def missing_legal_entity
    PaymentMailer.with(payment: Payment.last).missing_legal_entity
  end

  def missing_payout_method
    PaymentMailer.with(payment: Payment.last).missing_payout_method
  end

  def expired_payee
    PaymentMailer.with(payment: Payment.last).expired_payee
  end

  def expired_creator
    PaymentMailer.with(payment: Payment.last).expired_creator
  end

end
