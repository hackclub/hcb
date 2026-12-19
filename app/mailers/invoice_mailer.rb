# frozen_string_literal: true

class InvoiceMailer < ApplicationMailer
  def notify_organizers_sent
    @invoice = params[:invoice]
    @emails = team_notification_emails("invoice.sent", @invoice.sponsor.event, only_managers: true)

    mail to: @emails, subject: "#{@invoice.event.name}: #{@invoice.creator.name} sent an invoice to #{@invoice.sponsor.name}"
  end

  def notify_organizers_paid
    @invoice = params[:invoice]
    event = @invoice.sponsor.event
    @emails = team_notification_emails("invoice.paid", event)

    # On a big team, only whoever sent the invoice hears about it. Going by
    # the size of the team, not by how many of them still want these emails.
    if event.organizer_contact_emails.length > 10
      creator = @invoice.creator
      @emails = creator.notify?("invoice.paid", event:) ? [creator.email_address_with_name] : []
    end

    mail to: @emails, subject: "Payment from #{@invoice.sponsor.name} has arrived 💵"
  end

  def refunded
    @invoice = params[:invoice]
    mail to: params[:requested_by].email, subject: "Your request to refund an invoice to #{@invoice.sponsor.name} from #{@invoice.event.name} was processed."
  end

end
