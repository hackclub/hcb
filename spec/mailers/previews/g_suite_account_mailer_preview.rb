# frozen_string_literal: true

class GSuiteAccountMailerPreview < ActionMailer::Preview
  def notify_user_of_activation
    @recipient = GSuiteAccount.last
    GSuiteAccountMailer.notify_user_of_activation(
      recipient: @recipient.address,
      address: @recipient.address,
      password: @recipient.initial_password,
      event: @recipient.g_suite.event.name
    )
  end

  def notify_user_of_reset
    @recipient = GSuiteAccount.last
    GSuiteAccountMailer.notify_user_of_reset(
      recipient: @recipient.address,
      address: @recipient.address,
      password: @recipient.initial_password
    )
  end

  def notify_creator_of_bulk_upload
    g_suite = GSuite.last
    domain = g_suite.domain
    GSuiteAccountMailer.with(
      g_suite:,
      recipient: User.first,
      results: [
        { line_number: 2, address: "jane@#{domain}", status: "created", message: nil },
        { line_number: 3, address: "john@#{domain}", status: "skipped", message: "an account already exists" },
        { line_number: 4, address: "jo@#{domain}", status: "failed", message: "Entity already exists." },
      ]
    ).notify_creator_of_bulk_upload
  end

end
