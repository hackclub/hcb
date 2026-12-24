# frozen_string_literal: true

class GSuiteAccountMailer < ApplicationMailer
  # A record deleted before its email is sent won't come back, so don't retry.
  # (ActiveJob::DeserializationError is matched through its cause.)
  rescue_from(ActiveRecord::RecordNotFound) {}

  before_action(except: :notify_creator_of_bulk_upload) { @delivery_reason = "a Google Workspace account was created for you through HCB." }

  # The password must never be passed in: job arguments are stored in Redis and
  # logged in plaintext.
  #
  # TODO: drop legacy_details from both of these once emails enqueued before
  # they took a g_suite_account have been sent.
  def notify_user_of_activation(legacy_details = nil)
    set_sign_in_details(legacy_details)

    mail to: @recipient,
         subject: "Your Google Workspace account via HCB is ready!"
  end

  def notify_user_of_reset(legacy_details = nil)
    set_sign_in_details(legacy_details)

    mail to: @recipient,
         subject: "Your HCB Google Workspace password was reset"
  end

  def notify_creator_of_bulk_upload
    @g_suite = params[:g_suite]
    @results = params[:results].map(&:symbolize_keys)
    @created = @results.select { |r| r[:status] == "created" }
    @skipped = @results.select { |r| r[:status] == "skipped" }
    @failed = @results.select { |r| r[:status] == "failed" }
    @delivery_reason = "you uploaded a list of Google Workspace accounts to create for #{@g_suite.event.name}."

    subject = "Bulk Google Workspace upload for #{@g_suite.event.name}: #{@created.size} created"
    subject += ", #{@failed.size} failed" if @failed.any?

    mail to: params[:recipient].email_address_with_name, subject:
  end

  private

  def set_sign_in_details(legacy_details)
    if legacy_details
      @recipient, @address, @password, @event = legacy_details.values_at(:recipient, :address, :password, :event)
    else
      g_suite_account = params[:g_suite_account]

      @recipient = g_suite_account.backup_email
      @address = g_suite_account.address
      @password = g_suite_account.initial_password
      @event = g_suite_account.event.name
    end
  end

end
