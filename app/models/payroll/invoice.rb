# frozen_string_literal: true

# == Schema Information
#
# Table name: payroll_invoices
#
#  id                  :bigint           not null, primary key
#  aasm_state          :string           not null
#  amount_cents        :integer          not null
#  approved_at         :datetime
#  canceled_at         :datetime
#  currency            :string           default("USD"), not null
#  description         :text
#  end_date            :date
#  name                :text             not null
#  rejected_at         :datetime
#  start_date          :date
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  payment_id          :bigint
#  payroll_position_id :bigint           not null
#  reviewed_by_id      :bigint
#
# Indexes
#
#  index_payroll_invoices_on_payment_id           (payment_id)
#  index_payroll_invoices_on_payroll_position_id  (payroll_position_id)
#  index_payroll_invoices_on_reviewed_by_id       (reviewed_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (payment_id => payments.id)
#  fk_rails_...  (payroll_position_id => payroll_positions.id)
#  fk_rails_...  (reviewed_by_id => users.id)
#
module Payroll
  class Invoice < ApplicationRecord
    include AASM
    include Receiptable
    include HasPeriod
    include Hashid::Rails
    include Commentable

    has_paper_trail

    # The most files one invoice can hold.
    MAX_FILES = 10

    belongs_to :payroll_position, class_name: "Payroll::Position", inverse_of: :invoices
    belongs_to :reviewed_by, class_name: "User", optional: true
    belongs_to :payment, optional: true

    has_one :event, through: :payroll_position

    monetize :amount_cents, with_model_currency: :currency, numericality: { greater_than: 0, on: :create }

    validates :currency, inclusion: { in: Money::Currency.all.map(&:iso_code) }
    validate :currency_matches_position
    validate :position_accepting_invoices, on: :create
    validates :name, :start_date, :end_date, presence: true, on: :create
    validate :end_date_not_before_start_date
    validate :dates_within_position_period, on: :create

    after_create_commit :notify_manager

    aasm timestamps: true do
      state :submitted, initial: true
      state :approved
      state :rejected
      state :canceled

      event :mark_approved do
        after do |reviewed_by|
          update!(reviewed_by:)
          copy_receipts_to_payment!
        end
        transitions from: :submitted, to: :approved
      end

      event :mark_rejected do
        after do |reviewed_by|
          update!(reviewed_by:)
        end
        transitions from: :submitted, to: :rejected
      end

      # The contractor withdrew the invoice before the organization reviewed it.
      event :mark_canceled do
        transitions from: :submitted, to: :canceled
      end
    end

    def state_color
      case aasm_state.to_sym
      when :approved then "success"
      when :rejected then "error"
      when :canceled then "muted"
      else "warning"
      end
    end

    def reject(reviewed_by:)
      with_lock do
        next false unless submitted?

        mark_rejected!(reviewed_by)
        true
      end
    end

    def cancel
      with_lock do
        next false unless submitted?

        mark_canceled!
        true
      end
    end

    # Returns false if the invoice was already reviewed or the event can't cover it.
    def approve(reviewed_by:)
      with_lock do
        next false unless submitted?
        next false if MoneyService.convert_to_usd(amount_cents, currency) > event.balance_available_v2_cents

        update!(payment: Payment.create!(
          payee: payroll_position.payee,
          creator: reviewed_by,
          amount_cents:,
          currency:,
          purpose: name,
          classification: :general_services
        ))
        mark_approved!(reviewed_by)
        true
      end
    end

    def receipt_required?
      true
    end

    def marked_no_or_lost_receipt_at
      nil
    end

    # Approval copies the files to the payment (see copy_receipts_to_payment!),
    # so one added or removed after the review would never reach it.
    # ReceiptablePolicy and ReceiptPolicy stop both on a locked receiptable.
    def locked?
      !submitted?
    end

    # Whoever submitted the invoice: the contractor, or an organizer on their
    # behalf. Read from the create version rather than the files, which can be
    # removed or added by someone else while the invoice awaits review.
    # Invoices created outside a request (jobs, the console) have no submitter.
    def submitter
      User.find_by(id: versions.find_by(event: "create")&.whodunnit)
    end

    # Checked by Receipt whenever one is put on the invoice.
    def receipt_limit
      MAX_FILES
    end

    # The thread is the organization's: the contractor never sees it, so they
    # aren't told about it either. The organizers handling the invoice and
    # anyone already in the thread hear about new comments; admin-only comments
    # stay between the auditors among them.
    def comment_recipients_for(comment)
      users = [payroll_position.manager, reviewed_by]
      users += comments.map(&:user)
      users += comments.flat_map(&:mentioned_users)

      users = users.compact.uniq
      users = users.select(&:auditor?) if comment.admin_only?
      users.excluding(comment.user).reject(&:no_threads?).map(&:email_address_with_name)
    end

    def comment_mentionable(current_user: nil)
      (event.users + comments.includes(:user).map(&:user)).uniq
    end

    def comment_mailer_subject
      "New comment on #{name}."
    end

    def estimated_fee_details
      payout_method = payroll_position.legal_entity&.default_payout_method
      return nil if payout_method.nil?

      fee_cents = Payment.estimated_fee_cents(amount, payroll_position.event, payout_method)
      return nil if fee_cents.zero?

      { amount_cents: fee_cents, reason: payout_method.fee_reason }
    end

    def fee_charged?
      payment&.current_attempt&.fee_cents.present?
    end

    def charged_fee_details
      attempt = payment&.current_attempt
      return nil unless attempt&.fee_cents&.positive?

      { amount_cents: attempt.fee_cents, reason: attempt.payout_method.fee_reason }
    end

    private

    # The document the contractor uploaded is the receipt for the payment their
    # invoice triggers, so hand it over on approval. Payment::Attempt makes the
    # same hand-off from payment to transfer, but only at the moment it creates
    # the transfer — when the payee was ready to be paid straight away that
    # already happened, so catch the transfer's ledger item up here too.
    def copy_receipts_to_payment!
      return if payment.nil?

      [payment, payment.latest_payout&.ledger_item].compact.each do |receiptable|
        Receipt.reupload(old_receiptable: self, new_receiptable: receiptable)
      end
    end

    # Invoices uploaded and approved on a contractor's behalf need no review.
    def notify_manager
      return if approved?

      Payroll::InvoiceMailer.with(invoice: self).submitted.deliver_later
    end

    # Backstops Payroll::InvoicePolicy so a position's single post-expiry
    # final invoice can't be exceeded (e.g. by a double submit).
    def position_accepting_invoices
      return if payroll_position.accepting_invoices?

      errors.add(:base, "This position is no longer accepting invoices")
    end

    def currency_matches_position
      return if currency == payroll_position.currency

      errors.add(:currency, "must match the position's currency")
    end

    def end_date_not_before_start_date
      return if start_date.blank? || end_date.blank?

      errors.add(:end_date, "can't be before the start date") if end_date < start_date
    end

    def dates_within_position_period
      period = payroll_position.start_date..payroll_position.end_date
      errors.add(:start_date, "must be within the contract period") if start_date.present? && !period.cover?(start_date)
      errors.add(:end_date, "must be within the contract period") if end_date.present? && !period.cover?(end_date)
    end

  end
end
