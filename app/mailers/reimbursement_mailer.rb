# frozen_string_literal: true

class ReimbursementMailer < ApplicationMailer
  def invitation
    @report = params[:report]

    mail to: @report.user.email_address_with_name, subject: "Get reimbursed by #{@report.event.name} for #{@report.name}", from: hcb_email_with_name_of(@report.event), reply_to: @report.user == @report.inviter ? nil : @report.inviter&.email_address_with_name
  end

  def reimbursement_approved
    @report = params[:report]

    mail to: @report.user.email_address_with_name, subject: "[Reimbursements] Approved: #{@report.name}", from: hcb_email_with_name_of(@report.event)
  end

  def rejected
    @report = params[:report]

    mail to: @report.user.email_address_with_name, subject: "[Reimbursements] Rejected: #{@report.name}", from: hcb_email_with_name_of(@report.event)
  end

  def reminder
    @report = params[:report]

    mail to: @report.user.email_address_with_name, subject: "[Reimbursements] Reminder: submit #{@report.name} for review", from: hcb_email_with_name_of(@report.event)
  end

  def review_requested
    @report = params[:report]

    if @report.reviewer.present?
      mail to: @report.reviewer.email_address_with_name, subject: "[Reimbursements / #{@report.event.name}] Your Review Was Requested: #{@report.name}"
    else
      reviewers = @report.event.reimbursement_reviewers.where.not(id: @report.user)
      reviewers = User.where(id: @report.event.organizer_positions.manager.select(:user_id)).where.not(id: @report.user) unless reviewers.exists?
      to = reviewers.map(&:email_address_with_name)
      to << @report.event.config.contact_email if @report.event.config.contact_email.present?
      mail to:, subject: "[Reimbursements / #{@report.event.name}] Review Requested: #{@report.name}"
    end
  end

  def ach_failed
    @payout_holding = params[:reimbursement_payout_holding]
    @report = @payout_holding.report
    @reason = params[:reason]

    mail subject: "[Reimbursements] ACH transfer for #{@report.name} failed to send", to: @report.user.email_address_with_name
  end

  def wire_failed
    @payout_holding = params[:reimbursement_payout_holding]
    @report = @payout_holding.report
    @reason = params[:reason]

    mail subject: "[Reimbursements] Wire transfer for #{@report.name} failed to send", to: @report.user.email_address_with_name
  end

  def wise_transfer_failed
    @payout_holding = params[:reimbursement_payout_holding]
    @report = @payout_holding.report
    @reason = params[:reason]
    @cancelled = params[:cancelled]
    # Whether the money came back from Wise, as opposed to never having left.
    @returned = @cancelled && params.fetch(:returned, true)

    subject = if @cancelled
                "[Reimbursements] #{@report.name} was cancelled"
              else
                "[Reimbursements] Wise transfer for #{@report.name} failed to send"
              end

    mail subject:, to: @report.user.email_address_with_name
  end

  def paypal_transfer_failed
    @payout_holding = params[:reimbursement_payout_holding]
    @report = @payout_holding.report

    mail subject: "[Reimbursements] PayPal transfer for #{@report.name} failed to send", to: @report.user.email_address_with_name
  end

  def check_failed
    @payout_holding = params[:reimbursement_payout_holding]
    @report = @payout_holding.report
    @reason = params[:reason]

    mail subject: "[Reimbursements] Mailed check for #{@report.name} failed to send", to: @report.user.email_address_with_name
  end

  def failed_payout_reminder
    @payout_holding = params[:reimbursement_payout_holding]
    @report = @payout_holding.report
    @days = params[:days]

    mail subject: "[Reimbursements] Reminder: your payout for #{@report.name} still needs attention", to: @report.user.email_address_with_name, from: hcb_email_with_name_of(@report.event)
  end

  def expenses_approved
    @report = params[:report]
    # In the report's order, not the order their approvals were found in
    @expenses = params[:expenses].sort_by(&:expense_number)

    mail subject: "[Reimbursements] Expenses approved for #{@report.name}", to: @report.user.email_address_with_name
  end

end
