# frozen_string_literal: true

# == Schema Information
#
# Table name: charge_disputes
#
#  id                        :bigint           not null, primary key
#  amount_cents              :bigint           not null
#  currency                  :string           not null
#  deadline_reminder_sent_at :datetime
#  evidence_due_by           :datetime
#  reason                    :string           not null
#  status                    :string           not null
#  stripe_status             :string           not null
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  disputable_id             :bigint           not null
#  disputable_type           :string           not null
#  stripe_dispute_id         :string           not null
#
# Indexes
#
#  index_charge_disputes_on_disputable         (disputable_type,disputable_id)
#  index_charge_disputes_on_status             (status)
#  index_charge_disputes_on_stripe_dispute_id  (stripe_dispute_id) UNIQUE
#
# A payer's dispute (chargeback) of a donation or invoice payment, as Stripe
# reports it. Records are created and kept up to date from Stripe's
# `charge.dispute.*` webhooks (see ChargeDispute::SyncJob). The organization's
# managers are emailed when a dispute opens, as its response deadline
# approaches (see ChargeDispute::DeadlineReminderJob), and whenever its status
# changes. Moving the disputed funds is ChargeDisputeService's job.
class ChargeDispute < ApplicationRecord
  has_paper_trail

  # HCB needs time to put together and submit evidence once the organization
  # tells us what it wants to do, so organizers are asked to respond this long
  # before Stripe's deadline.
  RESPONSE_BUFFER = 2.days
  # Organizers who haven't responded are reminded this long before they're
  # asked to respond by.
  REMINDER_LEAD_TIME = 2.days

  belongs_to :disputable, polymorphic: true

  enum :status, {
    needs_response: "needs_response", # waiting on the organization and HCB to accept or counter it
    under_review: "under_review",     # countered; the card issuer is reviewing our evidence
    won: "won",
    lost: "lost",                     # countered and lost
    accepted: "accepted",             # accepted (lost) without a counter
    expired: "expired",               # lost because no evidence was submitted in time
    closed: "closed"                  # an inquiry, or a prevented dispute, that closed without a chargeback
  }, validate: true

  scope :open, -> { where(status: [:needs_response, :under_review]) }

  validates :stripe_dispute_id, presence: true, uniqueness: true
  validates :stripe_status, :reason, :currency, presence: true
  validates :amount_cents, numericality: { greater_than: 0 }

  before_save :reset_deadline_reminder, if: :evidence_due_by_changed?

  after_create_commit :notify_opened, if: :needs_response?
  after_update_commit :notify_status_changed, if: -> { saved_change_to_status? && !needs_response? }

  delegate :event, to: :disputable

  def self.status_from(stripe_dispute)
    case stripe_dispute.status
    when "needs_response", "warning_needs_response"
      :needs_response
    when "under_review", "warning_under_review"
      :under_review
    when "won"
      :won
    when "lost"
      evidence = stripe_dispute.evidence_details
      if evidence.submission_count.to_i.positive?
        :lost
      elsif evidence.past_due
        :expired
      else
        :accepted
      end
    when "warning_closed", "prevented"
      :closed
    else
      raise ArgumentError, "Unknown status for Stripe dispute #{stripe_dispute.id}: #{stripe_dispute.status}"
    end
  end

  # Creates or updates the dispute from Stripe's current copy, rather than a
  # webhook's, since Stripe doesn't deliver webhooks in order.
  def self.sync!(stripe_dispute_id)
    stripe_dispute = StripeService::Dispute.retrieve(stripe_dispute_id)
    charge_dispute = find_by(stripe_dispute_id:)

    if charge_dispute.nil?
      disputable = Invoice.find_by(stripe_charge_id: stripe_dispute.charge) ||
                   Donation.find_by(stripe_payment_intent_id: stripe_dispute.payment_intent)
      return Rails.error.unexpected("Received a charge dispute (#{stripe_dispute_id}) on a nonexistent invoice or donation") if disputable.nil?

      begin
        return create!(stripe_dispute_id:, disputable:, **attributes_from(stripe_dispute))
      rescue ActiveRecord::RecordNotUnique
        # Another webhook for this dispute created it first
        charge_dispute = find_by!(stripe_dispute_id:)
      end
    end

    charge_dispute.with_lock do
      # Fetch again under the lock, so a slower sync can't overwrite a newer one
      charge_dispute.update!(attributes_from(StripeService::Dispute.retrieve(stripe_dispute_id)))
    end

    charge_dispute
  end

  def self.attributes_from(stripe_dispute)
    {
      status: status_from(stripe_dispute),
      stripe_status: stripe_dispute.status,
      reason: stripe_dispute.reason,
      amount_cents: stripe_dispute.amount,
      currency: stripe_dispute.currency,
      evidence_due_by: stripe_dispute.evidence_details&.due_by&.then { |due_by| Time.at(due_by) }
    }
  end

  # An inquiry asks for information before the payer's bank decides whether
  # to file a chargeback; no funds are withdrawn yet.
  def inquiry?
    stripe_status.start_with?("warning_")
  end

  def open?
    needs_response? || under_review?
  end

  def respond_by
    return if evidence_due_by.nil?

    buffered = evidence_due_by - RESPONSE_BUFFER
    buffered.past? ? evidence_due_by : buffered
  end

  def reason_text
    reason.humanize
  end

  def status_text
    {
      needs_response: "Needs response",
      under_review: "Countered, under review",
      won: "Won",
      lost: "Lost",
      accepted: "Accepted",
      expired: "Expired",
      closed: "Closed"
    }.fetch(status.to_sym)
  end

  def payer_name
    disputable.is_a?(Invoice) ? disputable.sponsor.name : disputable.name
  end

  def stripe_dashboard_url
    "https://dashboard.stripe.com/#{"test/" unless StripeService.mode == :live}disputes/#{stripe_dispute_id}"
  end

  private

  def reset_deadline_reminder
    self.deadline_reminder_sent_at = nil
  end

  def notify_opened
    ChargeDisputeMailer.with(charge_dispute: self).opened.deliver_later
  end

  def notify_status_changed
    ChargeDisputeMailer.with(charge_dispute: self).status_changed.deliver_later
  end

end
