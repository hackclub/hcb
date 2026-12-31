# frozen_string_literal: true

class Payment
  class AttemptMailer < ApplicationMailer
    before_action :set_attempt

    def failed_creator
      mail to: @creator, subject: "[Action Required] Your payment to #{@payment.payee.display_name} failed to send"
    end

    def failed_payee
      @reason = params[:reason]
      # Passed in because this can render before the failure is committed.
      @expires_at = params[:expires_at]
      mail to: @recipients, subject: "We couldn't send your payment for #{@payment.purpose} from #{@payment.event.name}"
    end

    def failure_reminder
      @expires_at = @payment.expires_at
      mail to: @recipients, subject: "[Action Required] Your payment for \"#{@payment.purpose}\" from #{@payment.event.name} still can't be sent"
    end

    def sent_with_fee
      @fee = params[:fee]

      mail to: @creator, subject: "Your payment to #{@payment.payee.display_name} has been sent"
    end

    private

    def set_attempt
      @attempt = params[:attempt]
      @payment = @attempt.payment
      @recipients = @payment.legal_entity.users.map(&:email_address_with_name)
      @creator = @payment.creator.email_address_with_name
    end

  end

end
