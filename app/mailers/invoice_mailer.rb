# frozen_string_literal: true

class InvoiceMailer < ApplicationMailer
  include IndividualDelivery

  def notify_organizers_sent
    @invoice = params[:invoice]
    @emails = @invoice.sponsor.event.organizer_contact_emails(only_managers: true)

    mail_individually @emails, subject: "#{@invoice.event.name}: #{@invoice.creator.name} sent an invoice to #{@invoice.sponsor.name}"
  end

  def notify_organizers_paid
    @invoice = params[:invoice]
    @emails = @invoice.sponsor.event.organizer_contact_emails

    mail_individually @emails, subject: "Payment from #{@invoice.sponsor.name} has arrived 💵"
  end

  def refunded
    @invoice = params[:invoice]
    mail to: params[:requested_by].email, subject: "Your request to refund an invoice to #{@invoice.sponsor.name} from #{@invoice.event.name} was processed."
  end

end
