# frozen_string_literal: true

# == Schema Information
#
# Table name: payment_attempts
#
#  id               :bigint           not null, primary key
#  aasm_state       :string           not null
#  deleted_at       :datetime
#  failed_at        :datetime
#  fee_cents        :integer
#  sent_at          :datetime
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  payment_id       :bigint           not null
#  payout_id        :bigint
#  payout_method_id :bigint           not null
#  payout_type      :string
#
# Indexes
#
#  index_payment_attempts_on_payment_id        (payment_id)
#  index_payment_attempts_on_payout            (payout_type,payout_id)
#  index_payment_attempts_on_payout_method_id  (payout_method_id)
#
class Payment
  class Attempt < ApplicationRecord
    PAYOUT_METHOD_TRANSFER_MAPPING = {
      LegalEntity::PayoutMethod::Check        => IncreaseCheck,
      LegalEntity::PayoutMethod::AchTransfer  => AchTransfer,
      LegalEntity::PayoutMethod::Wire         => Wire,
      LegalEntity::PayoutMethod::WiseTransfer => WiseTransfer
    }.freeze

    # Days after a failure to remind the payee, ahead of Payment::EXPIRATION_PERIOD.
    FAILURE_REMINDER_DAYS = [7, 30, 60, 85].freeze

    include AASM
    acts_as_paranoid

    belongs_to :payment
    belongs_to :payout, polymorphic: true, optional: true
    belongs_to :payout_method, class_name: "LegalEntity::PayoutMethod"

    has_one :legal_entity, through: :payment

    scope :active, -> { where.not(aasm_state: ["failed", "rejected", "canceled"] ) }
    def active? = !(failed? || rejected? || canceled?)

    validate :other_attempts_failed
    validate :terminal_states_freeze_attempt, on: :update
    validate :transfer_matches_payout_method
    validate :legal_entity_payable, on: :create

    aasm timestamps: true do
      state :pending, initial: true
      state :under_review
      state :rejected
      state :sent
      state :successful
      state :failed
      state :canceled

      event :mark_under_review do
        transitions from: :pending, to: :under_review, if: -> { payout.present? }
        after do
          payment.mark_under_review!
        end
      end

      event :mark_sent do
        transitions from: :under_review, to: :sent
        after do
          payment.mark_sent!

          fee = calculate_fee_cents

          if fee.nil?
            Rails.error.unexpected "Missing USD amount for WiseTransfer #{payout.id} on payment attempt #{id}"
          elsif fee.negative?
            Rails.error.unexpected "Negative fee (#{fee}) calculated for payment attempt #{id} (payment #{payment_id})"
          else
            update!(fee_cents: fee)
            Payment::AttemptMailer.with(attempt: self, fee:).sent_with_fee.deliver_later if fee.positive?
          end
        end
      end

      event :mark_successful do
        transitions from: :sent, to: :successful
        after do
          payment.mark_successful!
        end
      end

      event :mark_failed do
        transitions from: [:pending, :under_review, :sent], to: :failed
        after do |options = {}|
          reason = options[:reason]

          # If this attempt transitioned directly from under_review,
          # the payment still needs to be bumped to sent.
          payment.mark_sent!(notify: false) if payment.under_review?

          Payment::AttemptMailer.with(attempt: self).failed_creator.deliver_later
          Payment::AttemptMailer.with(attempt: self, reason:, expires_at: Payment::EXPIRATION_PERIOD.from_now).failed_payee.deliver_later

          FAILURE_REMINDER_DAYS.each do |days|
            Payment::FailureReminderJob.set(wait: days.days).perform_later(self)
          end
        end
      end

      event :mark_rejected do
        transitions from: :under_review, to: :rejected
        after do
          payment.mark_rejected!
        end
      end

      # Only reject the attempt/payout, and reset the payment back to pending LE state
      event :mark_rejected_retryable do
        transitions from: :under_review, to: :rejected
        after do
          payout&.mark_rejected!
          payment.mark_pending_legal_entity!
        end
      end

      event :mark_canceled do
        transitions from: [:pending, :under_review, :sent], to: :canceled, if: -> { payout.nil? || payout&.can_cancel? }
        after do |canceled_by = nil|
          payout&.cancel!(canceled_by)
        end
      end
    end

    after_create :create_transfer!

    # Called by the payout when it has been sent out. Already sent/successful
    # attempts are skipped (e.g. an ACH going deposited -> in_transit), but
    # any other state means the payout and the attempt have diverged, so
    # report it rather than silently skipping.
    def payout_sent!
      return mark_sent! if may_mark_sent?
      return if sent? || successful?

      Rails.error.unexpected "#{payout_type} #{payout_id} was sent, but its payment attempt #{id} is #{aasm_state}"
    end

    def state_color
      return "info" if pending? || under_review? || sent?
      return "success" if successful?
      return "error" if rejected? || failed?

      "muted" # canceled
    end

    def state_text
      return "Processing" if pending? || under_review?

      return aasm_state.humanize
    end

    def calculate_fee_cents
      case payout
      when WiseTransfer
        # Use the transfer's own USD amount rather than its ledger item: the
        # ledger item is only re-mapped after the transaction commits, so during
        # mark_sent it still holds the quote from when the transfer was created,
        # not the amount the admin just entered.
        total_cents = payout.usd_amount_cents_or_quoted
        return nil if total_cents.nil?

        total_cents - MoneyService.convert_to_usd_wise(payment.amount_cents, payment.currency)
      when Wire
        payout.usd_amount_cents < payment.event.minimum_wire_amount_cents ? Wire::SMALL_WIRE_FEE_AMOUNT_CENTS : 0
      else
        0
      end
    end

    private

    def create_transfer!
      self.with_lock do
        payout_method = legal_entity.default_payout_method
        unless PAYOUT_METHOD_TRANSFER_MAPPING.key?(payout_method.details.class)
          raise ArgumentError, "🚨⚠️ unsupported payout method!"
        end

        begin
          # Savepoint so a failure here rolls back only the transfer (and its
          # pending transaction), leaving the attempt itself persisted so it
          # can be marked as failed below.
          transaction(requires_new: true) do
            transfer = payout_method.create_transfer(
              payment.event,
              amount: payment.amount_cents,
              memo: "Payment for \"#{payment.purpose}\".",
              payment_for: "Payment for \"#{payment.purpose}\".",
              # The payee's display name is only what the organizer typed;
              # payouts go out under the legal entity's (legal) name.
              recipient_name: legal_entity.name.presence || payment.payee.display_name,
              recipient_email: payment.payee.email,
              currency: payment.currency,
              user: payment.creator,
              purpose: :payment
            )

            # Attach the attempt before saving so the transfer's create
            # callbacks (and any failure handling in them) can see it.
            transfer.payment_attempt = self
            self.payout = transfer
            transfer.save!
            save!

            # The payment's receipts belong on the transfer's ledger item, which
            # only exists once its pending transaction commits. Attempts are
            # created inside their callers' transactions (the payment's lock,
            # a payee reassignment), so wait for the outermost one. A
            # rolled-back savepoint drops the block.
            ActiveRecord.after_all_transactions_commit do
              Receipt.reupload(old_receiptable: payment, new_receiptable: transfer.reload_ledger_item) # the association was cached as nil while the transfer's pending transaction was being created
            end

            mark_under_review!
          end
        rescue => e
          Rails.error.report(e)

          # Discard in-memory changes from the rolled-back savepoint (e.g. the
          # unsaved payout) so they aren't autosaved by mark_failed!.
          reload
          payment.reload
          mark_failed!
        end
      end
    end

    def other_attempts_failed
      if Payment::Attempt.active.where(payment:).excluding(self).any?
        errors.add(:base, "all other attempts for this payment must be failed, rejected, or canceled before creating a new attempt")
      end
    end

    def terminal_states_freeze_attempt
      if (failed? || successful? || rejected? || canceled?) && !aasm_state_changed?
        errors.add(:base, "failed, successful, rejected, or canceled payment attempts cannot be updated")
      end
    end

    def transfer_matches_payout_method
      if payout.present? && PAYOUT_METHOD_TRANSFER_MAPPING[payout_method.details.class] != payout.class
        errors.add(:base, "transfer type must match payout method")
      end
    end

    def legal_entity_payable
      unless legal_entity.payable?(requires_tax_form: payment.requires_tax_form)
        errors.add(:legal_entity, "must be payable")
      end
    end

  end

end
