# frozen_string_literal: true

# == Schema Information
#
# Table name: payments
#
#  id                :bigint           not null, primary key
#  aasm_state        :string           not null
#  amount_cents      :integer          not null
#  classification    :string           default("general_services"), not null
#  currency          :string           not null
#  purpose           :string           not null
#  rejected_at       :datetime
#  requires_tax_form :boolean          default(TRUE), not null
#  sent_at           :datetime
#  successful_at     :datetime
#  under_review_at   :datetime
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  creator_id        :bigint           not null
#  payee_id          :bigint           not null
#
# Indexes
#
#  index_payments_on_creator_id  (creator_id)
#  index_payments_on_payee_id    (payee_id)
#
class Payment < ApplicationRecord
  include AASM
  include Hashid::Rails
  include PgSearch::Model

  include PublicIdentifiable
  set_public_id_prefix :pay

  include Receiptable
  include Commentable
  include Freezable
  has_paper_trail

  belongs_to :payee
  belongs_to :creator, class_name: "User"

  has_one :event, through: :payee
  has_one :legal_entity, through: :payee
  has_many :attempts, -> { order(created_at: :desc) }, class_name: "Payment::Attempt", inverse_of: :payment
  has_one :current_attempt, -> { active }, class_name: "Payment::Attempt", inverse_of: :payment
  has_one :payroll_invoice, class_name: "Payroll::Invoice", inverse_of: :payment, dependent: :nullify
  has_one :payroll_position, through: :payroll_invoice

  monetize :amount_cents, with_model_currency: :currency

  validates :amount_cents, numericality: { greater_than: 0, message: "must be greater than 0" }
  validates :purpose, presence: true

  enum :classification, { goods: "goods", attorney_or_medical_services: "attorney_or_medical_services", general_services: "general_services" }, prefix: :for

  pg_search_scope :search_recipient, associated_against: { payee: [:display_name, :email] }
  # For viewers who can't see the payee's email (see `EventsController#payments`).
  pg_search_scope :public_search_recipient, associated_against: { payee: [:display_name] }
  pg_search_scope :search_purpose_and_event, against: [:purpose], associated_against: { event: [:name] }

  scope :successful_or_sent, -> { where(aasm_state: ["successful", "sent"]) }
  # Money that actually reached (or is on its way to) the payee: settled, or
  # sent with a transfer still in flight. A bounced transfer fails the attempt
  # but leaves the payment `sent`, so `sent` alone overcounts.
  scope :paid, -> { where(aasm_state: "successful").or(where(aasm_state: "sent").where(Payment::Attempt.active.where("payment_attempts.payment_id = payments.id").arel.exists)) }
  # Attributed by `sent_at`, which doesn't move when the transfer later settles.
  scope :paid_in_year, ->(year) { paid.where(sent_at: Time.zone.local(year).all_year) }
  scope :pending_or_under_review, -> { where(aasm_state: ["pending_legal_entity", "under_review"]) }
  # No transfer out, but one can still be made: waiting on the recipient, or the
  # last transfer failed. New payout details for the legal entity apply to these.
  scope :awaiting_transfer, -> { where(aasm_state: ["pending_legal_entity", "sent"]).where.not(Payment::Attempt.active.where("payment_attempts.payment_id = payments.id").arel.exists) }

  scope :awaiting_retry, -> {
    latest_attempt_state = Payment::Attempt
                           .where(Payment::Attempt.arel_table[:payment_id].eq(arel_table[:id]))
                           .order(created_at: :desc, id: :desc)
                           .limit(1)
                           .select(:aasm_state)

    where(aasm_state: ["pending_legal_entity", "sent"])
      .where(Arel::Nodes::Grouping.new(latest_attempt_state.arel).eq("failed"))
  }

  # A cheap first pass for `Payment::ExpireNightlyJob`; `past_expiration?` has the final say.
  scope :possibly_expired, -> {
    where(aasm_state: ["pending_legal_entity", "sent"], created_at: ..EXPIRATION_PERIOD.ago)
      .where.not(Payment::Attempt.active.where("payment_attempts.payment_id = payments.id").arel.exists)
  }

  # How long a payment can go without a new attempt before it expires.
  EXPIRATION_PERIOD = 90.days
  ACCEPTANCE_REMINDER_DAYS = [1, 2, 7, 14, 30, 60, 80, 85, 89].freeze

  aasm timestamps: true do
    state :pending_legal_entity, initial: true # We're waiting on the LE to complete tasks before payment can be sent
    state :under_review # HCB reviewing the underlying transfer
    state :sent
    state :successful
    state :rejected
    state :canceled
    state :expired # Automatically closed after EXPIRATION_PERIOD without a new attempt

    event :mark_under_review do
      transitions from: [:pending_legal_entity, :sent], to: :under_review
    end

    event :mark_pending_legal_entity do
      transitions from: :under_review, to: :pending_legal_entity
      after do
        PaymentMailer.with(payment: self).missing_tax_information.deliver_later
      end
    end

    event :mark_sent do
      transitions from: :under_review, to: :sent
      # AASM passes event kwargs to callbacks as a positional hash.
      after do |options = {}|
        PaymentMailer.with(payment: self).sent.deliver_later unless options[:notify] == false
      end
    end

    event :mark_rejected do
      transitions from: :under_review, to: :rejected
    end

    event :mark_successful do
      transitions from: :sent, to: :successful
    end

    event :mark_canceled do
      transitions from: [:pending_legal_entity, :under_review, :sent], to: :canceled, if: -> { current_attempt.nil? || current_attempt.may_mark_canceled? }
      after do |canceled_by = nil|
        current_attempt&.mark_canceled!(canceled_by)
      end
    end

    event :mark_expired do
      transitions from: [:pending_legal_entity, :sent], to: :expired, if: -> { past_expiration? }
      after_commit do
        PaymentMailer.with(payment: self).expired_payee.deliver_later
        PaymentMailer.with(payment: self).expired_creator.deliver_later
      end
    end
  end

  before_save :set_requires_tax_form, if: -> { new_record? || classification_changed? }

  after_create_commit do
    payable = legal_entity&.payable?(requires_tax_form:)

    if payable && legal_entity.default_payout_method_ready?
      create_payment_attempt!
    else
      send_initial_email
    end
  end

  after_create_commit do
    schedule_acceptance_reminders if awaiting_recipient_onboarding?
  end

  def self.estimated_fee_cents(amount, event, payout_method)
    case payout_method.details
    when LegalEntity::PayoutMethod::Wire
      if MoneyService.convert_to_usd(amount.cents, amount.currency.to_s) < event.minimum_wire_amount_cents
        Wire::SMALL_WIRE_FEE_AMOUNT_CENTS
      else
        0
      end
    when LegalEntity::PayoutMethod::WiseTransfer
      Rails.cache.fetch("payment_estimated_wise_fee_cents/#{amount.currency}/#{amount.cents}", expires_in: 1.hour) do
        quote = WiseTransfer.generate_detailed_quote(amount)
        (quote[:with_fees_usd_amount] - quote[:without_fees_usd_amount]).cents
      end
    else
      0
    end
  end

  def send_initial_email
    if missing_tax_information?
      PaymentMailer.with(payment: self).missing_tax_information.deliver_later
    elsif legal_entity.nil?
      PaymentMailer.with(payment: self).missing_legal_entity.deliver_later
    elsif legal_entity.payable?(requires_tax_form:)
      PaymentMailer.with(payment: self).missing_payout_method.deliver_later
    end
  end

  def retry!
    create_payment_attempt!
  end

  # Whether the last transfer fell through and another can be tried.
  def retryable?
    return false if rejected? || canceled?

    attempts.any? && attempts.none?(&:active?)
  end

  # Where the money went, or will go once the payment can be sent.
  def payout_method
    attempts.first&.payout_method || legal_entity&.default_payout_method
  end

  def latest_payout
    attempts.first&.payout # `attempts` is ordered newest first
  end

  def all_comments
    Comment.where(commentable: [self, *attempts.filter_map { |attempt| attempt.payout&.ledger_item || attempt.payout&.local_hcb_code }]).order(:created_at)
  end

  def popover_path
    Rails.application.routes.url_helpers.payment_path(id: hashid, frame: true)
  end

  # Idempotent: safe to call any number of times, from any code path that
  # touches the associated legal entity (tax form completion, payout method
  # creation, payee reassignment). Only ever creates a payment attempt —
  # never sends mail, so repeated calls can't spam a recipient with reminders.
  def refresh_legal_entity_state!
    return unless pending_legal_entity?
    return unless legal_entity&.payable?(requires_tax_form:)
    return unless legal_entity.default_payout_method_ready?
    return if attempts.any?(&:active?)

    create_payment_attempt!
  end

  # When this payment will expire if no new attempt is made, or nil if it
  # isn't waiting on one. The clock restarts when an attempt fails, not when it
  # was created: a mailed check can fail months after it was sent.
  def expires_at
    return unless pending_legal_entity? || sent?

    latest_attempt = attempts.first
    return if latest_attempt.nil? && sent?
    return if latest_attempt&.active?

    # Only failures have their own timestamp. Attempts can't be updated once
    # they've ended, so for the rest `updated_at` is when that happened.
    waiting_since = latest_attempt ? (latest_attempt.failed_at || latest_attempt.updated_at) : created_at
    waiting_since + EXPIRATION_PERIOD
  end

  def past_expiration? = expires_at&.past? || false

  def expire!
    # Locked so that this can't race with a retry (see `create_payment_attempt!`).
    with_lock do
      next unless may_mark_expired?

      mark_expired! || raise(ActiveRecord::RecordInvalid, self)
    end
  end

  def receipt_required?
    true
  end

  def marked_no_or_lost_receipt_at
    nil
  end


  def state_color
    return "info" if ["under_review", "pending_legal_entity", "sent"].include?(aasm_state)
    return "success" if aasm_state == "successful"
    return "error" if aasm_state == "rejected"

    "muted" # canceled or expired
  end

  def state_text
    return "Awaiting recipient" if pending_legal_entity?
    return "Processing" if under_review?

    return aasm_state.humanize
  end

  def memo
    "Payment to #{payee.display_name} for #{purpose}"
  end

  def awaiting_recipient_onboarding?
    return false unless pending_legal_entity?

    if legal_entity&.managed?
      return missing_tax_information? && (legal_entity.needs_tax_legal_entity? || legal_entity.linked_tax_legal_entity?)
    end

    legal_entity.nil? || missing_tax_information? || !legal_entity.default_payout_method_ready?
  end

  # Never true for payments that don't need a tax form (e.g. goods), even if the
  # legal entity isn't payable for another reason, like a ban.
  def missing_tax_information?
    requires_tax_form && !legal_entity&.payable?
  end

  def update_requires_tax_form
    set_requires_tax_form
    save!
  end

  # Computes the up-to-date value for records that haven't been (re)saved
  # since a relevant change, e.g. a payment built but not yet persisted.
  def requires_tax_form
    set_requires_tax_form if new_record? || classification_changed?
    super
  end

  private

  def set_requires_tax_form
    self.requires_tax_form = !(payee.legal_entity&.corporation? && !for_attorney_or_medical_services?) && !for_goods?
  end

  def schedule_acceptance_reminders
    ACCEPTANCE_REMINDER_DAYS.each do |days|
      Payment::AcceptanceReminderJob.set(wait: days.days).perform_later(self)
    end
  end

  def create_payment_attempt!
    self.with_lock do
      raise ArgumentError, "this payment was rejected" if rejected?
      raise ArgumentError, "this payment was canceled" if canceled?
      raise ArgumentError, "this payment expired" if expired?
      raise ArgumentError, "all attempts must be failed, rejected, or canceled" if attempts.any?(&:active?)
      raise ArgumentError, "the default payout method is missing, unsupported, or incomplete" unless legal_entity&.default_payout_method_ready?

      attempts.create!(payout_method: legal_entity.default_payout_method)
    end
  end

end
