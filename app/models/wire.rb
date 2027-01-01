# frozen_string_literal: true

# == Schema Information
#
# Table name: wires
#
#  id                        :bigint           not null, primary key
#  aasm_state                :string           not null
#  account_number_bidx       :string           not null
#  account_number_ciphertext :string           not null
#  address_city              :string
#  address_line1             :string
#  address_line2             :string
#  address_postal_code       :string
#  address_state             :string
#  amount_cents              :integer          not null
#  approved_at               :datetime
#  bic_code_bidx             :string           not null
#  bic_code_ciphertext       :string           not null
#  canceled_at               :datetime
#  currency                  :string           default("USD"), not null
#  deposited_at              :datetime
#  failed_at                 :datetime
#  memo                      :string           not null
#  payment_for               :string           not null
#  recipient_country         :integer
#  recipient_email           :string           not null
#  recipient_information     :jsonb
#  recipient_name            :string           not null
#  rejected_at               :datetime
#  return_reason             :text
#  send_email_notification   :boolean          default(FALSE)
#  uetr                      :string
#  usd_amount_cents_estimate :integer
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  canceled_by_id            :bigint
#  column_id                 :text
#  event_id                  :bigint           not null
#  ledger_id                 :bigint           not null
#  payment_recipient_id      :bigint
#  user_id                   :bigint           not null
#
# Indexes
#
#  index_wires_on_canceled_by_id                  (canceled_by_id)
#  index_wires_on_column_id                       (column_id) UNIQUE
#  index_wires_on_event_id                        (event_id)
#  index_wires_on_event_id_and_created_at_and_id  (event_id,created_at,id)
#  index_wires_on_ledger_id                       (ledger_id)
#  index_wires_on_payment_recipient_id            (payment_recipient_id)
#  index_wires_on_uetr                            (uetr)
#  index_wires_on_user_id                         (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (canceled_by_id => users.id)
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (ledger_id => ledgers.id)
#  fk_rails_...  (user_id => users.id)
#
class Wire < ApplicationRecord
  SMALL_WIRE_FEE_AMOUNT_CENTS = 25_00

  has_paper_trail
  include HasPaperTrailHelpers

  include PgSearch::Model
  pg_search_scope :search_recipient, against: [:recipient_name, :recipient_email]
  # For viewers who can't see the recipient's email (see
  # `EventsController#transfers`).
  pg_search_scope :public_search_recipient, against: [:recipient_name]
  has_encrypted :account_number, :bic_code
  blind_index :account_number, :bic_code

  has_one :ledger_item, class_name: "Ledger::Item", as: :linked_object
  has_many :approval_attempts, as: :transfer, class_name: "Governance::Admin::Transfer::ApprovalAttempt", inverse_of: :transfer
  has_one :reimbursement_payout_holding, class_name: "Reimbursement::PayoutHolding", inverse_of: :wire, required: false
  has_one :payment_attempt, as: :payout, class_name: "Payment::Attempt"
  has_one :payment, through: :payment_attempt

  validates_length_of :payment_for, maximum: 140

  include AASM
  include Freezable
  include HasPaymentRecipient

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :wir

  include HasWireRecipient
  include AssignsCurrencyFirst

  def payment_recipient_attributes
    %i[address_line1 address_line2 address_city address_state address_postal_code recipient_country account_number bic_code recipient_information]
  end

  belongs_to :event
  # The ledger the money leaves. That's always the event's ledger for now, but
  # it won't be once transfers can come from other ledgers.
  belongs_to :ledger
  before_validation :assign_ledger, if: -> { new_record? || will_save_change_to_event_id? }
  belongs_to :user
  belongs_to :canceled_by, class_name: "User", optional: true

  has_one :canonical_pending_transaction

  monetize :amount_cents, as: "amount", with_model_currency: :currency


  include PublicActivity::Model
  tracked owner: proc { |controller, record| record.user || controller&.current_user }, event_id: proc { |controller, record| record.event.id }, only: [:create]

  before_save :store_usd_estimate, if: -> { new_record? || will_save_change_to_amount_cents? || will_save_change_to_currency? }

  after_create do
    create_canonical_pending_transaction!(
      event:,
      amount_cents: -1 * usd_amount_cents,
      memo: "Wire to #{recipient_name}".strip,
      date: created_at
    )
  end

  validates_presence_of :memo, :payment_for, :recipient_name, :recipient_email
  validates_email_format_of :recipient_email, if: :recipient_email_changed?
  normalizes :recipient_email, with: ->(recipient_email) { recipient_email.strip.downcase }

  # A payment's wire can be any amount: below the minimum, the organization is
  # charged a fee instead (see Payment::Attempt#calculate_fee_cents).
  validate on: :create, if: -> { payment_attempt.nil? } do
    if !user.admin? && usd_amount_cents < Event.find(event.id).minimum_wire_amount_cents
      errors.add(:amount, " must be more than or equal to #{ApplicationController.helpers.render_money event.minimum_wire_amount_cents} (USD).")
    end
  end

  aasm timestamps: true, whiny_persistence: true do
    state :pending, initial: true
    state :approved
    state :rejected
    state :deposited
    state :failed

    event :mark_approved do
      after do
        WireMailer.with(wire: self).notify_recipient.deliver_later if self.send_email_notification
        payment_attempt&.payout_sent!
      end
      transitions from: :pending, to: :approved
    end

    event :mark_rejected do
      after do
        canonical_pending_transaction.decline!
        payment_attempt.mark_rejected! if payment_attempt&.may_mark_rejected?
        create_activity(key: "wire.rejected")
      end
      transitions from: [:pending, :approved], to: :rejected
    end

    event :mark_deposited do
      transitions from: :approved, to: :deposited
      after do
        payment_attempt&.mark_successful!
      end
    end

    event :mark_failed do
      transitions from: [:deposited, :approved], to: :failed
      after do |reason = nil|
        if reimbursement_payout_holding.present?
          ReimbursementMailer.with(reimbursement_payout_holding:, reason:).wire_failed.deliver_later
          reimbursement_payout_holding.mark_failed!
        elsif payment_attempt.present?
          payment_attempt.mark_failed!(reason:)
        else
          WireMailer.with(wire: self, reason:).notify_failed.deliver_later
        end
        create_activity(key: "wire.failed", owner: nil)
        update(return_reason: reason)
      end
    end
  end

  validates :amount_cents, numericality: { greater_than: 0, message: "must be positive!" }

  validate on: :create do
    if usd_amount_cents > event.balance_available_v2_cents
      errors.add(:base, "You don't have enough money to send this transfer! Your balance is #{(event.balance_available_v2_cents / 100).to_money.format}. At current exchange rates, this transfer would cost #{(usd_amount_cents / 100).to_money.format} (USD).")
    end
  end

  def state
    if pending?
      :muted
    elsif rejected? || failed?
      :error
    elsif deposited?
      :success
    else
      :info
    end
  end

  def state_text
    aasm_state.humanize
  end

  alias_attribute :name, :recipient_name

  include HasHcbCode
  has_hcb_code TransactionGroupingEngine::Calculate::HcbCode::WIRE_CODE, persisted_only: true

  def admin_dropdown_description
    "#{Money.from_cents(amount_cents, currency).format} to #{recipient_name} (#{recipient_email}) from #{event.name}"
  end

  # Keep in sync with Wire.usd_amount_cents_by_id, which computes this for many wires at once.
  def usd_amount_cents
    return -1 * local_hcb_code.amount_cents unless local_hcb_code.nil? || local_hcb_code.no_transactions?

    return amount_cents if currency == "USD"

    usd_amount_cents_estimate || converted_usd_amount_cents
  end

  # Batch version of #usd_amount_cents (keep in sync). Returns { wire_id => cents }.
  def self.usd_amount_cents_by_id(wires)
    codes = wires.map(&:hcb_code)
    ct_sums = CanonicalTransaction.where(hcb_code: codes).group(:hcb_code).sum(:amount_cents)
    pt_sums = CanonicalPendingTransaction.where(hcb_code: codes).group(:hcb_code).sum(:amount_cents)

    wires.to_h do |wire|
      cents = if ct_sums.key?(wire.hcb_code)
                -ct_sums[wire.hcb_code]
              elsif pt_sums.key?(wire.hcb_code)
                -pt_sums[wire.hcb_code]
              elsif wire.currency == "USD"
                wire.amount_cents
              else
                wire.usd_amount_cents_estimate || MoneyService.convert_to_usd(wire.amount_cents, wire.currency)
              end

      [wire.id, cents]
    end
  end

  def send_wire!
    return unless may_mark_approved?

    account_number_id = (event.column_account_number || event.create_column_account_number)&.column_id

    column_counterparty = ColumnService.post("/counterparties", {
      idempotency_key: self.id.to_s,
      routing_number_type: "bic",
      routing_number: bic_code,
      account_number:,
      account_type: recipient_information["account_type"],
      wire: {
        beneficiary_name: recipient_name,
        beneficiary_email: recipient_email,
        beneficiary_phone:,
        beneficiary_address: {
          line_1: address_line1,
          line_2: address_line2,
          city: address_city,
          state: address_state,
          postal_code: address_postal_code,
          country_code: recipient_country
        },
        beneficiary_legal_id: recipient_information["legal_id"],
        beneficiary_type: recipient_information["legal_type"],
        local_bank_code: recipient_information["local_bank_code"],
        local_account_number: recipient_information["local_account_number"]
      }.compact_blank
    }.compact_blank)

    column_wire_transfer = ColumnService.post("/transfers/international-wire", {
      idempotency_key: self.id.to_s,
      amount: amount_cents,
      currency_code: currency,
      counterparty_id: column_counterparty["id"],
      description: payment_for,
      account_number_id:,
      message_to_beneficiary_bank: "please contact with the beneficiary",
      remittance_info: {
        general_info: recipient_information["remittance_info"]
      },
      purpose_code: recipient_information["purpose_code"]
    }.compact_blank)

    self.column_id = column_wire_transfer["id"]
    self.uetr = column_wire_transfer["uetr"]
    mark_approved
    save!
  end

  # Long enough for a slow wire or a return to settle; organizers can copy a fresh link after that.
  TRACKING_LINK_EXPIRY = 90.days

  # Lets the recipient follow the wire without an HCB account.
  def tracking_url
    Rails.application.routes.url_helpers.track_wire_url(self, s: signed_id(purpose: :tracking, expires_in: TRACKING_LINK_EXPIRY))
  end

  def can_cancel?
    pending?
  end

  def cancel!(canceled_by = nil)
    self.canceled_at = Time.current
    self.canceled_by = canceled_by
    mark_rejected!
  end

  def column_wire_details
    return nil unless column_id.present?

    @column_wire_details ||= ColumnService.international_wire(column_id)
  end

  private

  # The exchange rate moves, so keep what the wire was worth when its amount was set.
  def store_usd_estimate
    self.usd_amount_cents_estimate = currency == "USD" ? nil : converted_usd_amount_cents
  end

  # Creating a wire reads this several times, and each conversion fetches exchange rates.
  def converted_usd_amount_cents
    @converted_usd_amount_cents ||= {}
    @converted_usd_amount_cents[[amount_cents, currency]] ||= MoneyService.convert_to_usd(amount_cents, currency)
  end

  def assign_ledger
    self.ledger = event&.ledger
  end

  # Column wants a leading `+` with dashes after the country code, e.g.
  # `+55-21-99999-9999`
  def beneficiary_phone
    phone = recipient_information["phone"]
    return nil if phone.blank?

    parsed = Phonelib.parse(phone, recipient_country)
    return phone unless parsed.valid?

    parsed.international.tr(" ", "-")
  end

end
