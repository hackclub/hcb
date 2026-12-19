# frozen_string_literal: true

class GSuiteAccountMailer < ApplicationMailer
  before_action(except: :notify_creator_of_bulk_upload) { @delivery_reason = "a Google Workspace account was created for you through HCB." }

  def notify_user_of_activation(params)
    @recipient = params[:recipient]
    @address = params[:address]
    @password = params[:password]
    @event = params[:event]

    mail to: @recipient,
         subject: "Your Google Workspace account via HCB is ready!"
  end

  def notify_user_of_reset(params)
    @recipient = params[:recipient]
    @address = params[:address]
    @password = params[:password]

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

end
