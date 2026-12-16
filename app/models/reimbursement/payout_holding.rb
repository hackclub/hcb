# frozen_string_literal: true

# == Schema Information
#
# Table name: reimbursement_payout_holdings
#
#  id                       :bigint           not null, primary key
#  aasm_state               :string           not null
#  amount_cents             :integer          not null
#  hcb_code                 :string
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  ach_transfer_id          :bigint
#  increase_check_id        :bigint
#  paypal_transfer_id       :bigint
#  reimbursement_reports_id :bigint           not null
#  wire_id                  :bigint
#  wise_transfer_id         :bigint
#
# Indexes
#
#  index_reimbursement_payout_holdings_on_ach_transfer_id           (ach_transfer_id)
#  index_reimbursement_payout_holdings_on_increase_check_id         (increase_check_id)
#  index_reimbursement_payout_holdings_on_paypal_transfer_id        (paypal_transfer_id)
#  index_reimbursement_payout_holdings_on_reimbursement_reports_id  (reimbursement_reports_id)
#  index_reimbursement_payout_holdings_on_updated_at                (updated_at)
#  index_reimbursement_payout_holdings_on_wire_id                   (wire_id)
#  index_reimbursement_payout_holdings_on_wise_transfer_id          (wise_transfer_id)
#
module Reimbursement
  class PayoutHolding < ApplicationRecord
    include AASM
    include HasBookTransfer
    include HasHcbCode

    include Hashid::Rails
    hashid_config salt: ""

    include PublicIdentifiable
    set_public_id_prefix :rph

    has_paper_trail

    REMINDER_DAYS = [3, 7, 14].freeze

    has_one :ledger_item, class_name: "Ledger::Item", as: :linked_object
    has_many :expense_payouts, class_name: "Reimbursement::ExpensePayout", foreign_key: "reimbursement_payout_holdings_id", inverse_of: :payout_holding
    belongs_to :report, foreign_key: "reimbursement_reports_id", inverse_of: :payout_holding
    belongs_to :ach_transfer, optional: true, inverse_of: :reimbursement_payout_holding
    belongs_to :increase_check, optional: true, inverse_of: :reimbursement_payout_holding
    belongs_to :paypal_transfer, optional: true, inverse_of: :reimbursement_payout_holding
    belongs_to :wire, optional: true, inverse_of: :reimbursement_payout_holding
    belongs_to :wise_transfer, optional: true, inverse_of: :reimbursement_payout_holding

    after_create :set_and_create_hcb_code
    belongs_to :local_hcb_code, foreign_key: "hcb_code", primary_key: "hcb_code", class_name: "HcbCode", inverse_of: :reimbursement_payout_holding, optional: true
    has_one :canonical_pending_transaction, foreign_key: "reimbursement_payout_holding_id", inverse_of: :reimbursement_payout_holding

    after_create do
      CanonicalPendingTransaction.create!(
        reimbursement_payout_holding: self,
        event:,
        amount_cents:,
        memo: hcb_code,
        date: created_at,
        fronted: true
      )
    end

    aasm do
      state :pending, initial: true
      state :in_transit
      state :settled
      state :sent
      state :failed
      state :reversed

      event :mark_in_transit do
        transitions from: :pending, to: :in_transit
      end

      event :mark_settled do
        transitions from: [:in_transit, :failed], to: :settled
      end

      event :mark_sent do
        transitions from: :settled, to: :sent
        after do
          # Logged on the report, since this holding belongs to the reimbursement
          # clearing organization rather than the report's.
          report.create_activity(key: "reimbursement_report.reimbursed", owner: report.user, recipient: report.user, event_id: report.event&.id)
        end
      end

      event :mark_failed do
        after do
          failure_id = current_failure_id
          next if failure_id.nil?

          REMINDER_DAYS.each do |days|
            Reimbursement::FailedPayoutReminderJob.set(wait: days.days).perform_later(self, days, failure_id)
          end
        end

        transitions from: [:sent, :settled], to: :failed
      end

      event :mark_reversed do
        transitions from: :failed, to: :reversed
      end
    end

    # Failed payouts that went out on a rail other than Wise. Their amount is
    # the report's USD total, whereas a Wise payout is quoted with Wise's own
    # fee and conversion when the report is approved, so one of these can only
    # be sent again on a non-Wise rail or reversed.
    scope :failed_non_wise, -> { failed.where(wise_transfer_id: nil) }

    validate do
      if Reimbursement::PayoutHolding.where(reimbursement_reports_id:).excluding(self).any?
        errors.add(:base, "A reimbursement report can only have one payout holding.")
      end
    end

    def event
      @event ||= Event.find(EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
    end

    def payout_transfer
      ach_transfer || increase_check || paypal_transfer || wire || wise_transfer
    end

    def awaiting_wise_transfer?
      wise_transfer.nil? && !failed? && !reversed?
    end

    def cancel_failed_payout
      return false unless failed? && expense_payouts.all?(&:settled?)

      reverse!
      true
    rescue => e
      
      # Raise error if not fully reversed and engr need to complete reversal
      half_reversed = reload.reversed?
      Rails.error.report(e, severity: half_reversed ? :error : :warning, context: { reimbursement_payout_holding_id: id, half_reversed: })
      note_half_reversal(e) if half_reversed

      false
    end

    # Version id of the latest transition into `failed`, used to tie reminder jobs to a single failure.
    def current_failure_id
      versions.where_object_changes_to(aasm_state: "failed").last&.id
    end

    def reverse!(reversed_by: User.system_user)
      raise ArgumentError, "must be a reimbursed report" unless report.reimbursed?
      raise ArgumentError, "must be a failed payout holding" unless failed?
      raise ArgumentError, "ACH must have been rejected / failed" unless ach_transfer.nil? || ach_transfer.failed? || ach_transfer.rejected?
      raise ArgumentError, "PayPal transfer must have been rejected" unless paypal_transfer.nil? || paypal_transfer.rejected?
      raise ArgumentError, "a check must have been rejected / stopped" unless increase_check.nil? || increase_check.column_rejected? || increase_check.column_stopped?
      raise ArgumentError, "a wire must have been rejected / failed" unless wire.nil? || wire.rejected? || wire.failed?
      raise ArgumentError, "a Wise transfer must have been rejected / failed" unless wise_transfer.nil? || wise_transfer.rejected? || wise_transfer.failed?
      # Expense payouts can be reversed in any non-reversed state: pending ones are just declined
      # (no book transfer was sent), in transit / settled ones get a reverse book transfer.
      raise ArgumentError, "expense payouts must not already be reversed" if expense_payouts.any?(&:reversed?)

      ActiveRecord::Base.transaction do

        mark_reversed!

        # This is the created_at of the first payout holding that had a CPT
        if self.created_at <= DateTime.parse("2024-08-09 00:45:12.992236000 UTC +00:00")
          canonical_pending_transaction&.decline!
        else
          canonical_pending_transaction.decline!
        end

        # these are reversed because this is reverse!
        sender_bank_account_id = ColumnService::Accounts.id_of(book_transfer_receiving_account)
        receiver_bank_account_id = ColumnService::Accounts.id_of(book_transfer_originating_account)

        ColumnService.post "/transfers/book",
                           idempotency_key: "#{self.public_id}_reversed",
                           amount: amount_cents.abs,
                           currency_code: "USD",
                           sender_bank_account_id:,
                           receiver_bank_account_id:,
                           description: short_code_memo
      end

      expense_payouts.each do |expense_payout|
        expense_payout.reverse!
      end

      report.mark_reversed!(reversed_by:)
    end

    private

    def note_half_reversal(error)
      unreversed = expense_payouts.reload.reject(&:reversed?)
      remaining = []
      remaining << "#{unreversed.size} of #{expense_payouts.size} expense payouts still need reversing" if unreversed.any?
      remaining << "the report still needs marking as reversed" unless report.reload.reversed?

      Rails.error.handle do
        report.comments.create!(
          user: User.system_user,
          admin_only: true,
          content: "⚠️ Cancelling this report automatically stopped partway (#{error.class}: #{error.message.truncate(200)}). " \
                   "The payout holding was reversed, but #{remaining.to_sentence}. " \
                   "This won't be retried, and the Reverse button no longer works here, so it needs finishing by hand."
        )
      end
    end

    def set_and_create_hcb_code
      self.update_column(:hcb_code, "HCB-#{::TransactionGroupingEngine::Calculate::HcbCode::PAYOUT_HOLDING_CODE}-#{id}")
      HcbCode.find_or_create_by(hcb_code:)
    end

  end
end
