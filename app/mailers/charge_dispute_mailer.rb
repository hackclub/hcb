# frozen_string_literal: true

class ChargeDisputeMailer < ApplicationMailer
  before_action :set_charge_dispute

  # Replies go to the operations team, who submit the organization's response
  # to Stripe.
  default to: -> { @event.organizer_contact_emails(only_managers: true) },
          reply_to: OPERATIONS_EMAIL

  def opened
    mail subject: "[#{@event.name}] #{@payer_name} disputed their #{@payment_description}: please reply by #{@charge_dispute.respond_by&.strftime("%B %-d, %Y") || "as soon as possible"}"
  end

  def deadline_approaching
    mail subject: "[#{@event.name}] Reminder: please reply about the dispute of #{@payer_name}'s #{@payment_description} by #{@charge_dispute.respond_by.strftime("%B %-d, %Y")}"
  end

  def status_changed
    subject = {
      under_review: "We've countered the dispute of #{@payer_name}'s #{@payment_description}",
      won: "The dispute of #{@payer_name}'s #{@payment_description} was won",
      lost: "The dispute of #{@payer_name}'s #{@payment_description} was lost",
      accepted: "The dispute of #{@payer_name}'s #{@payment_description} was accepted",
      expired: "The dispute of #{@payer_name}'s #{@payment_description} expired",
      closed: "The dispute of #{@payer_name}'s #{@payment_description} was closed"
    }.fetch(@charge_dispute.status.to_sym)

    mail subject: "[#{@event.name}] #{subject}"
  end

  private

  def set_charge_dispute
    @charge_dispute = params[:charge_dispute]
    @event = @charge_dispute.event
    @payer_name = @charge_dispute.payer_name
    @payment_description = "#{ApplicationController.helpers.render_money(@charge_dispute.amount_cents)} #{@charge_dispute.disputable.is_a?(Invoice) ? "invoice payment" : "donation"}"
  end

end
