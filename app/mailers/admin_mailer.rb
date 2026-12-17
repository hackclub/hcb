# frozen_string_literal: true

class AdminMailer < ApplicationMailer
  include Rails.application.routes.url_helpers
  default to: -> { operations_team }

  def cash_withdrawal_notification
    @hcb_code = params[:hcb_code]

    mail subject: "[#{ApplicationController.helpers.render_money(@hcb_code.amount)} WITHDRAWN] #{@hcb_code.event.name} / #{@hcb_code.stripe_card.user.name}"
  end

  def reminders
    @tasks = []

    OrganizerPositionDeletionRequest.under_review.find_each do |opdr|
      if opdr.created_at < 24.hours.ago
        next if opdr.comments.by_admin.exists?

        @tasks << {
          url: organizer_position_deletion_requests_url(opdr),
          label: "[OPDR] #{opdr.organizer_position.user.name} (#{opdr.event.name}) (Requested by #{opdr.submitted_by.name})"
        }
      end
    end

    AchTransfer.pending.find_each do |ach|
      if ach.created_at < 24.hours.ago
        next if ach.comments.by_admin.exists? || ach.local_hcb_code.all_comments.by_admin.exists?

        @tasks << {
          url: ach_start_approval_admin_url(ach),
          label: "[ACH] #{ApplicationController.helpers.render_money ach.amount} #{ach.payment_for} (#{ach.event.name}) (Requested by #{ach.creator&.name || "Unknown User"})"
        }
      end
    end

    IncreaseCheck.pending.find_each do |check|
      if check.created_at < 24.hours.ago
        next if check.local_hcb_code.all_comments.by_admin.exists?

        @tasks << {
          url: increase_check_process_admin_url(check),
          label: "[Check] #{ApplicationController.helpers.render_money check.amount} #{check.payment_for} (#{check.event.name}) (Requested by #{check.user&.name || "Unknown User"})"
        }
      end
    end

    Reimbursement::Report.reimbursement_requested.find_each do |report|
      if report.reimbursement_requested_at < 24.hours.ago
        next if report.comments.by_admin.exists?

        @tasks << {
          url: reimbursement_report_url(report),
          label: "[Reimbursement::Report] #{ApplicationController.helpers.render_money report.amount} #{report.name} (#{report.event.name}) (Requested by #{report.user.name})"
        }
      end
    end

    Disbursement.reviewing.find_each do |disbursement|
      if disbursement.created_at < 24.hours.ago
        next if disbursement.local_hcb_code.all_comments.by_admin.exists?

        @tasks << {
          url: disbursement_process_admin_url(disbursement),
          label: "[Disbursement] #{ApplicationController.helpers.render_money disbursement.amount} #{disbursement.name} (#{disbursement.source_event.name} to #{disbursement.destination_event.name}) (Requested by #{disbursement.requested_by&.name || "Unknown User"})"
        }
      end
    end

    CheckDeposit.manual_submission_required.find_each do |check_deposit|
      @tasks << {
        url: admin_check_deposit_url(check_deposit),
        label: "[Check Deposit] #{ApplicationController.helpers.render_money check_deposit.amount} for #{check_deposit.event.name} (Submitted by #{check_deposit.created_by&.name || "Unknown User"})"
      }
    end

    return if @tasks.none?

    mail(
      to: [
        *operations_team,
        User.find_by_public_id("usr_gvt01n")&.email_address_with_name # Daamin
      ].compact,
      subject: "24 Hour Reminders for the Operations Team"
    )
  end

  INCOMING_FUNDS_REPORT_RECIPIENTS = [
    "usr_MVtap3", # Lucy
    "usr_wVtRav", # Mel
  ].freeze

  INCOMING_FUNDS_THRESHOLD_CENTS = 10_000_00

  def incoming_funds_report
    @starting_at = params.fetch(:starting_at)
    @ending_at = params.fetch(:ending_at)

    @ledger_items = Ledger::Query.new({
                                        "$and": [
                                          { amount_cents: { "$gte": INCOMING_FUNDS_THRESHOLD_CENTS } },
                                          { datetime: { "$gte": @starting_at } },
                                          { datetime: { "$lt": @ending_at } },
                                          { status: { "$in": %w[pending settled] } },
                                          { linked_object_type: { "$ne": "Disbursement::Incoming" } },
                                        ]
                                      }).execute(ledgers: Ledger.where(primary: true, event: EventMappingEngine::EventIds::HACK_CLUB_HQ)).to_a
    return if @ledger_items.none?

    mail(
      to: INCOMING_FUNDS_REPORT_RECIPIENTS.filter_map { |id| User.find_by_public_id(id)&.email_address_with_name },
      subject: "[HCB] #{@ledger_items.size} incoming #{"payment".pluralize(@ledger_items.size)} of #{ApplicationController.helpers.render_money_short(INCOMING_FUNDS_THRESHOLD_CENTS)}+ to HQ this week (#{ApplicationController.helpers.render_money(@ledger_items.sum(&:amount_cents))})"
    )
  end

  # Sent when an admin remaps a transaction that was first mapped in a previous month, which the
  # transaction page warns about before letting them through.
  def remapped_transaction
    @canonical_transaction = params.fetch(:canonical_transaction)
    @user = params.fetch(:user)
    @previous_event = params[:previous_event]
    @first_mapped_at = params[:first_mapped_at]

    mail(
      to: accounting,
      subject: "[Transaction Remap] #{@canonical_transaction.memo} (##{@canonical_transaction.id}) was remapped to #{@canonical_transaction.event&.name || "no event"} [#{@canonical_transaction.local_hcb_code&.hcb_code}]"
    )
  end

  def blocked_authorization
    @stripe_card = params.fetch(:stripe_card)
    @event = @stripe_card.event
    @merchant_category = params.fetch(:merchant_category)

    mail(
      to: OPERATIONS_EMAIL,
      subject: "#{@event.name}: Stripe card authorization blocked"
    )
  end

  def failed_assertion_job(job:, job_id:, anomalies:)
    @anomalies = anomalies
    @job = job
    @job_id = job_id

    mail(
      to: engineers,
      subject: "Ledger assertion job #{job} failed with #{anomalies.length} anomalies"
    )
  end

  private

  def operations_team
    [
      Credentials.fetch(:SLACK_NOTIFICATIONS_EMAIL),
      User.find_by_public_id("usr_MVtap3")&.email_address_with_name # Lucy
    ].compact
  end

  def engineers
    User.where(email: ["gary@hackclub.com", "luke@hackclub.com", "ian@hackclub.com"]).pluck(:email)
  end

  def accounting
    [
      User.find_by_public_id("usr_JptgR1"), # Sierra
      User.find_by_public_id("usr_MVtap3")  # Lucy
    ].compact.map(&:email_address_with_name).presence || operations_team
  end

end
