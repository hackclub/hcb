# frozen_string_literal: true

# == Schema Information
#
# Table name: ach_transfers
#
#  id                        :bigint           not null, primary key
#  aasm_state                :string           not null
#  account_number_bidx       :string
#  account_number_ciphertext :text
#  amount                    :integer
#  approved_at               :datetime
#  bank_name                 :string
#  canceled_at               :datetime
#  company_entry_description :string
#  company_name              :string
#  confirmation_number       :text
#  deposited_at              :datetime
#  failed_at                 :datetime
#  in_transit_at             :datetime
#  invoiced_at               :date
#  payment_for               :text
#  recipient_email           :string
#  recipient_name            :string
#  recipient_tel             :string
#  rejected_at               :datetime
#  resent_at                 :datetime
#  return_reason             :text
#  returned_at               :datetime
#  routing_number_bidx       :string
#  routing_number_ciphertext :text
#  same_day                  :boolean          default(FALSE), not null
#  scheduled_arrival_date    :datetime
#  scheduled_at              :datetime
#  scheduled_on              :date
#  send_email_notification   :boolean          default(FALSE)
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  canceled_by_id            :bigint
#  column_id                 :text
#  creator_id                :bigint
#  event_id                  :bigint           not null
#  increase_id               :text
#  ledger_id                 :bigint           not null
#  payment_recipient_id      :bigint
#  processor_id              :bigint
#  reversal_column_id        :text
#
# Indexes
#
#  index_ach_transfers_on_account_number_bidx             (account_number_bidx)
#  index_ach_transfers_on_canceled_by_id                  (canceled_by_id)
#  index_ach_transfers_on_column_id                       (column_id) UNIQUE
#  index_ach_transfers_on_creator_id                      (creator_id)
#  index_ach_transfers_on_event_id                        (event_id)
#  index_ach_transfers_on_event_id_and_created_at_and_id  (event_id,created_at,id)
#  index_ach_transfers_on_increase_id                     (increase_id) UNIQUE
#  index_ach_transfers_on_ledger_id                       (ledger_id)
#  index_ach_transfers_on_payment_recipient_id            (payment_recipient_id)
#  index_ach_transfers_on_processor_id                    (processor_id)
#  index_ach_transfers_on_reversal_column_id              (reversal_column_id) UNIQUE
#  index_ach_transfers_on_routing_number_bidx             (routing_number_bidx)
#  index_ach_transfers_on_updated_at                      (updated_at)
#
# Foreign Keys
#
#  fk_rails_...  (canceled_by_id => users.id)
#  fk_rails_...  (creator_id => users.id)
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (ledger_id => ledgers.id)
#
class AchTransfer < ApplicationRecord
  # Column caps the ACH transfer `description` field at 255 characters.
  # https://docs.column.com/api/ach-transfer/create-an-ach-transfer/
  PAYMENT_FOR_MAX_LENGTH = 255

  # Transfers built by HCB itself describe themselves using text with no length
  # limit of its own (a report's name, a payment's title). Those descriptions
  # get shortened rather than failing validation, which would leave a payout
  # stuck. Records predating the validation are exempt from it, so this is also
  # applied when handing a description to Column.
  def self.truncate_payment_for(payment_for)
    payment_for&.truncate(PAYMENT_FOR_MAX_LENGTH)
  end

  # The reasons Column accepts for reversing an ACH credit, with how they read
  # to an admin. https://docs.column.com/api/ach-transfer/reverse-an-ach-transfer/
  REVERSAL_REASONS = {
    "duplicated_entry"           => "Duplicate of another transfer",
    "incorrect_amount"           => "Incorrect amount",
    "incorrect_receiver_account" => "Incorrect recipient account",
    "credit_later_than_intended" => "Sent later than intended",
  }.freeze

  has_paper_trail skip: [:account_number, :routing_index] # ciphertext columns will still be tracked
  has_encrypted :account_number
  blind_index :account_number
  has_encrypted :routing_number
  blind_index :routing_number
  monetize :amount, as: "amount_money"

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :ach

  include AASM
  include Commentable
  include Payoutable
  include HasPaymentRecipient
  include Freezable

  def payment_recipient_attributes
    %i[bank_name account_number routing_number]
  end

  include PgSearch::Model
  pg_search_scope :search_recipient, against: [:recipient_name], using: { tsearch: { prefix: true, dictionary: "english" } }, ranked_by: "ach_transfers.created_at"

  include PublicActivity::Model
  tracked owner: proc { |controller, record| record.creator || controller&.current_user }, event_id: proc { |controller, record| record.event.id }, only: [:create]

  has_one :ledger_item, class_name: "Ledger::Item", as: :linked_object
  has_many :approval_attempts, as: :transfer, class_name: "Governance::Admin::Transfer::ApprovalAttempt", inverse_of: :transfer
  belongs_to :creator, class_name: "User", optional: true
  belongs_to :processor, class_name: "User", optional: true
  belongs_to :canceled_by, class_name: "User", optional: true
  belongs_to :event
  # The ledger the money leaves. That's always the event's ledger for now, but
  # it won't be once transfers can come from other ledgers.
  belongs_to :ledger
  before_validation :assign_ledger, if: -> { new_record? || will_save_change_to_event_id? }

  validates :amount, numericality: { greater_than: 0, message: "must be greater than 0" }

  validates :routing_number, presence: true, unless: :payment_recipient
  validates :account_number, presence: true, unless: :payment_recipient
  validates :recipient_name, presence: true, unless: :payment_recipient

  validates :account_number, format: { with: /\A\d+\z/, message: "must be only numbers" }, allow_blank: true
  validates :routing_number, format: { with: /\A\d{9}\z/, message: "must be 9 digits" }, allow_blank: true
  validates :bank_name, presence: true, on: :create, unless: :payment_recipient

  validates_email_format_of :recipient_email, allow_nil: true, if: :recipient_email_changed?
  normalizes :recipient_email, with: ->(recipient_email) { recipient_email.strip.downcase }
  validates_presence_of :recipient_email, on: :create
  validate :scheduled_on_must_be_in_the_future, on: :create
  validate on: :create do
    if amount > event.balance_available_v2_cents
      errors.add(:base, "You don't have enough money to send this transfer! Your balance is #{(event.balance_available_v2_cents / 100).to_money.format}.")
    end
  end
  validates :payment_for, length: { maximum: PAYMENT_FOR_MAX_LENGTH }, if: :payment_for_changed?
  validates :company_entry_description, length: { maximum: 10 }, allow_blank: true
  validates :company_name, length: { maximum: 16 }, allow_blank: true
  # validates :invoiced_at, presence: true, on: :create
  validates(
    :invoiced_at,
    comparison: {
      less_than_or_equal_to: ->(ach_transfer) { ach_transfer.created_at || Date.current },
      message: "cannot be after the transfer creation date"
    },
    allow_nil: true,
    on: :create
  )

  has_one :t_transaction, class_name: "Transaction", inverse_of: :ach_transfer
  has_one :raw_pending_outgoing_ach_transaction, foreign_key: :ach_transaction_id
  has_one :canonical_pending_transaction, through: :raw_pending_outgoing_ach_transaction
  has_one :employee_payment, class_name: "Employee::Payment", as: :payout
  has_one :reimbursement_payout_holding, class_name: "Reimbursement::PayoutHolding", inverse_of: :ach_transfer, required: false
  has_one :payment_attempt, as: :payout, class_name: "Payment::Attempt"
  has_one :payment, through: :payment_attempt

  scope :scheduled_for_today, -> { scheduled.where(scheduled_on: ..Date.today) }

  scope :realtime, -> { where("column_id ILIKE 'rttr%'") }

  after_initialize do
    self.same_day = true
  end

  aasm timestamps: true, whiny_persistence: true do
    state :pending, initial: true
    state :scheduled
    state :in_transit
    state :rejected
    state :failed
    state :deposited

    event :mark_in_transit do
      after do
        AchTransferMailer.with(ach_transfer: self).notify_recipient.deliver_later if self.send_email_notification
        employee_payment.mark_paid! if employee_payment.present?
        payment_attempt&.payout_sent!
      end
      transitions from: :pending, to: :in_transit, after: -> { self.approved_at = Time.current }
      transitions from: :scheduled, to: :in_transit
      transitions from: :deposited, to: :in_transit, after: -> { self.resent_at = Time.current }
    end

    event :mark_rejected do
      # `processed_by` is the staff member who rejected it. Canceling (see
      # #cancel!) isn't processing: it gives `canceled_by` instead, and is
      # logged as a cancellation rather than a rejection.
      after do |processed_by = nil, canceled_by = nil|
        canonical_pending_transaction&.decline!
        # A scheduled transfer has no pending transaction to decline, so its
        # intended ledger item learns of the rejection here instead.
        ledger_item&.refresh! if canonical_pending_transaction.nil?
        update!(processor: processed_by) if processed_by.present?
        if canceled_by.present?
          create_activity(key: "ach_transfer.canceled", owner: canceled_by)
        else
          create_activity(key: "ach_transfer.rejected", owner: processed_by)
        end
        employee_payment&.mark_rejected!(send_email: false) # Operations will manually reach out
        payment_attempt.mark_rejected! if payment_attempt&.may_mark_rejected?
      end
      transitions from: :pending, to: :rejected
      # It had already been approved, so this calls off a transfer that was
      # going ahead rather than turning it down.
      transitions from: :scheduled, to: :rejected, after: -> { self.canceled_at = Time.current }
    end

    event :mark_deposited do
      transitions from: :in_transit, to: :deposited
      after do
        payment_attempt&.mark_successful!
        # A resent transfer can be deposited again (mark_in_transit accepts
        # deposited transfers), so only log the first deposit.
        unless PublicActivity::Activity.exists?(trackable: self, key: "ach_transfer.deposited")
          create_activity(key: "ach_transfer.deposited", owner: nil)
        end
      end
    end

    event :mark_scheduled do
      transitions from: :pending, to: :scheduled, after: -> { self.approved_at = Time.current }
    end

    # `returned` is whether the money went out and came back, as opposed to the
    # bank canceling the transfer before sending it.
    event :mark_failed do
      after do |reason: nil|
        if reimbursement_payout_holding.present?
          ReimbursementMailer.with(reimbursement_payout_holding:, reason:).ach_failed.deliver_later
          reimbursement_payout_holding.mark_failed!
        elsif employee_payment.present?
          employee_payment.mark_failed!(reason:)
        elsif payment_attempt.present?
          payment_attempt.mark_failed!(reason:)
        else
          AchTransferMailer.with(ach_transfer: self, reason:).notify_failed.deliver_later
        end
        create_activity(key: "ach_transfer.failed", owner: nil)
      end
      transitions from: [:in_transit, :deposited], to: :failed, after: ->(options = {}) do
        self.return_reason = options[:reason]
        # Once deposited, the only way to fail is to be returned.
        self.returned_at = Time.current if options[:returned] || deposited?
      end
    end
  end

  before_validation { self.recipient_name = recipient_name.presence&.strip }

  before_validation do
    self.company_name = "HCB (Hack Club)" # Column requires "Hack Club" to be included in the company_name for all outgoing ACHs
  end

  include HasHcbCode
  has_hcb_code TransactionGroupingEngine::Calculate::HcbCode::ACH_TRANSFER_CODE, eager_create: true

  after_create unless: -> { scheduled_on.present? } do
    create_raw_pending_outgoing_ach_transaction!(amount_cents: -amount, date_posted: scheduled_on || created_at)
    raw_pending_outgoing_ach_transaction.create_canonical_pending_transaction!(
      event:,
      amount_cents: -amount,
      memo: raw_pending_outgoing_ach_transaction.memo,
      date: raw_pending_outgoing_ach_transaction.date_posted,
    )
  end

  # A scheduled transfer has no pending transaction until the day it's sent
  # (AchTransfer::DailyJob, then the nightly import), so eagerly create its
  # ledger item on creation, as Invoice does. It starts "intended" (no CTs or
  # CPTs) and is filled in when the pending transaction maps back to it
  # (CanonicalPendingTransaction#calculated_ledger_item). Until then it is what
  # the transfer's receipts, comments and tags hang off.
  after_create_commit if: -> { scheduled_on.present? && ledger_item.nil? } do
    safely do
      # amount_cents stays 0 — it's the balance-impacting amount, which is only
      # realized once the pending transaction maps back to this item. memo and
      # status are recomputed by Ledger::Item#refresh! on create; intended_at
      # preserves the creation time through it (see #calculate_intended_at).
      create_ledger_item!(amount_cents: 0, datetime: created_at, intended_at: created_at, memo: "ACH to #{smart_memo}", short_code: local_hcb_code.short_code, hcb_code: local_hcb_code)
    end
  end

  def send_ach_transfer!
    return unless may_mark_in_transit?

    account_number_id = (event.column_account_number || event.create_column_account_number)&.column_id

    column_ach_transfer = ColumnService.post("/transfers/ach", {
      idempotency_key: self.id.to_s,
      amount:,
      currency_code: "USD",
      type: "CREDIT",
      entry_class_code: "PPD",
      counterparty: {
        name: recipient_name,
        account_number:,
        routing_number:,
      },
      company_name:,
      company_entry_description:,
      description: AchTransfer.truncate_payment_for(payment_for),
      account_number_id:,
      same_day:,
    }.compact_blank)

    mark_in_transit
    self.column_id = column_ach_transfer["id"]

    save!
  end

  def send_realtime_transfer!
    return unless may_mark_in_transit?

    account_number_id = (event.column_account_number || event.create_column_account_number)&.column_id

    column_counterparty = ColumnService.post("/counterparties", {
      idempotency_key: self.id.to_s,
      account_number:,
      routing_number:
    }.compact_blank)

    column_realtime_transfer = ColumnService.post("/transfers/realtime", {
      idempotency_key: self.id.to_s,
      amount:,
      currency_code: "USD",
      counterparty_id: column_counterparty["id"],
      description: AchTransfer.truncate_payment_for(payment_for),
      account_number_id:,
    }.compact_blank)

    mark_in_transit
    self.column_id = column_realtime_transfer["id"]

    save!
  end

  def realtime?
    column_id&.starts_with?("rttr")
  end

  def can_cancel?
    pending? || scheduled?
  end

  def cancel!(canceled_by = nil)
    transaction do
      mark_rejected!(nil, canceled_by)
      update!(canceled_at: canceled_at || Time.current, canceled_by:)
    end
  end

  def reversed?
    reversal_column_id.present?
  end

  # Column reverses an outgoing ACH transfer at most once, and only within
  # five banking days of its settlement. Realtime transfers use another rail
  # with no reversals. https://docs.column.com/ach/reversals/
  def may_reverse?
    deposited? && column_id.present? && !realtime? && !reversed?
  end

  # Pulls the deposited funds back from the recipient. Column sends the
  # reversal as a separate ACH transfer, so its id is kept to recognize the
  # funds as this transfer's when they land (CanonicalTransaction#linked_object_v2).
  # Column keeps the original transfer settled, and so does HCB.
  def reverse!(reason, description: nil, processed_by: nil)
    raise ArgumentError, "only a deposited ACH transfer can be reversed" unless may_reverse?
    raise ArgumentError, "unknown reversal reason: #{reason.inspect}" unless REVERSAL_REASONS.key?(reason)

    reversal = ColumnService.post(
      "/transfers/ach/#{column_id}/reverse",
      { reason:, description: self.class.truncate_payment_for(description.presence), idempotency_key: "reverse_#{id}" }.compact
    )

    update!(reversal_column_id: reversal["id"])
    create_activity(key: "ach_transfer.reversed", owner: processed_by, parameters: { reason: })
  end

  def approve!(processed_by = nil, send_realtime: false)
    GovernanceService::Admin::Transfer::Approval.new(
      transfer: self,
      amount_cents: amount,
      user: processed_by,
    ).ensure_may_approve!

    if scheduled_on.present?
      mark_scheduled!
    elsif send_realtime
      send_realtime_transfer!
    else
      send_ach_transfer!
    end

    update!(processor: processed_by) if processed_by.present?
  end

  def status
    aasm.current_state
  end

  alias_attribute :name, :recipient_name

  def status_text
    aasm.human_state
  end

  alias_method :state_text, :status_text

  def status_text_long
    case status
    when :deposited then "Deposited successfully"
    when :scheduled then "Scheduled for #{scheduled_on.strftime("%B %-d, %Y")}"
    when :in_transit then "In transit"
    when :pending then "Waiting on HCB approval"
    when :rejected then "Rejected"
    else status_text
    end
  end

  def state
    case status
    when :deposited then :success
    when :in_transit then :info
    when :scheduled then :pending
    when :pending then :pending
    when :rejected then :error
    when :failed then :error
    end
  end

  def state_icon
    "checkmark" if deposited?
  end

  def approved?
    !pending?
  end

  def admin_dropdown_description
    "#{event.name} - #{recipient_name} | #{ApplicationController.helpers.render_money amount}"
  end

  def smart_memo
    recipient_name.to_s
  end

  def estimated_arrival
    # https://column.com/docs/ach/timing

    now = ActiveSupport::TimeZone.new("America/Los_Angeles").now

    return scheduled_on if scheduled_on.present?
    return now if realtime?

    if same_day? && now.workday?
      return now.change(hour: 10, minute: 0, second: 0) if now < now.change(hour: 7, min: 15, sec: 0)
      return now.change(hour: 14, minute: 0, second: 0) if now < now.change(hour: 11, min: 30, sec: 0)
      return now.change(hour: 15, minute: 0, second: 0) if now < now.change(hour: 13, min: 30, sec: 0)
    end

    return 0.business_days.after(now).change(hour: 5, min: 30, sec: 0) unless now.workday?

    return 1.business_day.after(now).change(hour: 5, min: 30, sec: 0)
  end

  private

  def assign_ledger
    self.ledger = event&.ledger
  end

  def scheduled_on_must_be_in_the_future
    if scheduled_on.present? && scheduled_on.before?(Date.today)
      errors.add(:scheduled_on, "must be in the future")
    end
  end

end
