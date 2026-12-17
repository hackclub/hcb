# frozen_string_literal: true

module Payroll
  class PositionMailer < ApplicationMailer
    def onboarding
      @position = params[:position]
      @payee = @position.payee
      @event = @position.event

      subject = if @position.renewal_of
                  "[Action Required] Sign your renewed contract with #{@event.name}"
                else
                  "[Action Required] Complete your onboarding to get paid as a contractor for #{@event.name}"
                end

      mail to: recipients,
           subject:,
           reply_to: reply_to_addresses
    end

    def onboarding_reminder
      @position = params[:position]
      @payee = @position.payee
      @event = @position.event
      @next_step = @position.next_onboarding_step

      mail to: recipients,
           subject: "[Action Required] Finish your onboarding to get paid by #{@event.name}",
           reply_to: reply_to_addresses
    end

    def onboarded
      @position = params[:position]

      subject = if @position.renewal_of
                  "#{@position.payee.display_name}'s contract with #{@position.event.name} has been renewed"
                else
                  "#{@position.payee.display_name} has been onboarded as a contractor for #{@position.event.name}"
                end

      mail to: @position.event.organizer_contact_emails(only_managers: true), subject:
    end

    def expiring_soon
      @position = params[:position]
      @event = @position.event

      mail to: @position.manager&.email_address_with_name || @event.organizer_contact_emails(only_managers: true),
           subject: "#{@position.payee.display_name}'s contract for #{@event.name} expires on #{@position.end_date.to_fs(:long)}"
    end

    def terminated
      @position = params[:position]
      @payee = @position.payee

      subject = if @position.unsigned_renewal?
                  "The renewal of your contract with #{@position.event.name} has been canceled"
                else
                  "Your contracting position for #{@position.event.name} has been terminated"
                end

      mail to: recipients, subject:
    end

    private

    def recipients
      legal_entity = @payee.legal_entity

      if legal_entity&.users&.any?
        legal_entity.users.map(&:email_address_with_name)
      else
        [@payee.email]
      end
    end

    def reply_to_addresses
      manager_emails = @event.organizer_contact_emails(only_managers: true, include_contact_email: false)
      creator_email = @position.contracts.not_voided.first&.party(:organizer)&.user&.email_address_with_name

      [*manager_emails, creator_email].compact.uniq
    end

  end
end
