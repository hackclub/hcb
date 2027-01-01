# frozen_string_literal: true

class PaymentMailer < ApplicationMailer
  before_action :set_payment

  # For payments that don't need a tax form, where the recipient still has to
  # choose who's being paid.
  def missing_legal_entity
    mail to: @recipients, subject: initial_subject
  end

  def missing_payout_method
    mail to: @recipients, subject: initial_subject
  end

  def missing_tax_information
    @initial = params[:initial]

    mail to: @recipients, subject: @initial ? initial_subject : "[Action Required] Submit tax information to receive your payment for \"#{@payment.purpose}\" from #{@payment.event.name}"
  end

  def sent
    mail to: @recipients, subject: "Your payment for \"#{@payment.purpose}\" is on the way!"
  end

  def acceptance_reminder
    @tax_incomplete = @payment.missing_tax_information?
    @legal_entity_missing = @payment.legal_entity.nil?
    @payout_incomplete = !@payment.legal_entity&.default_payout_method_ready?
    mail to: @recipients, subject: "[Action Required] Finish setup to receive your payment for \"#{@payment.purpose}\" from #{@payment.event.name}"
  end

  def expired_payee
    mail to: @recipients, subject: "Your payment for \"#{@payment.purpose}\" from #{@payment.event.name} has expired"
  end

  def expired_creator
    mail to: @payment.creator.email_address_with_name, subject: "Your payment to #{@payment.payee.display_name} has expired"
  end

  private

  def initial_subject
    "[Action Required] You're being paid #{ApplicationController.helpers.render_money(@payment.amount_cents)} for \"#{@payment.purpose}\" from #{@payment.event.name}"
  end

  def set_payment
    @payment = params[:payment]

    if @payment.legal_entity.present? && !@payment.legal_entity.managed?
      @recipients = @payment.legal_entity.users.map(&:email_address_with_name)
    else
      @recipients = [@payment.payee.email]
    end
  end

end
