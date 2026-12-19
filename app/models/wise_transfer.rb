# frozen_string_literal: true

# == Schema Information
#
# Table name: wise_transfers
#
#  id                               :bigint           not null, primary key
#  aasm_state                       :string           not null
#  address_city                     :string
#  address_line1                    :string
#  address_line2                    :string
#  address_postal_code              :string
#  address_state                    :string
#  amount_cents                     :integer          not null
#  approved_at                      :datetime
#  bank_name                        :string
#  currency                         :string           not null
#  payment_for                      :string           not null
#  quoted_usd_amount_cents          :integer
#  recipient_country                :integer          not null
#  recipient_email                  :string           not null
#  recipient_information_ciphertext :text
#  recipient_name                   :string           not null
#  recipient_phone_number           :text
#  return_reason                    :text
#  sent_at                          :datetime
#  usd_amount_cents                 :integer
#  created_at                       :datetime         not null
#  updated_at                       :datetime         not null
#  event_id                         :bigint           not null
#  ledger_id                        :bigint           not null
#  user_id                          :bigint           not null
#  wise_id                          :text
#  wise_recipient_id                :text
#
# Indexes
#
#  index_wise_transfers_on_event_id   (event_id)
#  index_wise_transfers_on_ledger_id  (ledger_id)
#  index_wise_transfers_on_user_id    (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (ledger_id => ledgers.id)
#  fk_rails_...  (user_id => users.id)
#
class WiseTransfer < ApplicationRecord
  include PgSearch::Model
  pg_search_scope :search_recipient, against: [:recipient_name, :recipient_email]
  # For viewers who can't see the recipient's email (see
  # `EventsController#transfers`).
  pg_search_scope :public_search_recipient, against: [:recipient_name]

  has_encrypted :recipient_information, type: :json

  include AASM
  include Freezable

  include HasWiseRecipient

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :wse

  has_one :ledger_item, class_name: "Ledger::Item", as: :linked_object
  has_many :approval_attempts, as: :transfer, class_name: "Governance::Admin::Transfer::ApprovalAttempt", inverse_of: :transfer
  belongs_to :event
  # The ledger the money leaves. That's always the event's ledger for now, but
  # it won't be once transfers can come from other ledgers.
  belongs_to :ledger
  before_validation :assign_ledger, if: -> { new_record? || will_save_change_to_event_id? }
  belongs_to :user
  has_paper_trail
  include HasPaperTrailHelpers

  has_one :canonical_pending_transaction

  has_one :reimbursement_payout_holding, class_name: "Reimbursement::PayoutHolding", inverse_of: :wise_transfer, required: false
  has_one :payment_attempt, as: :payout, class_name: "Payment::Attempt"
  has_one :payment, through: :payment_attempt

  monetize :amount_cents, as: "amount", with_model_currency: :currency
  monetize :usd_amount_cents, as: "usd_amount", allow_nil: true

  validates :amount_cents, numericality: { greater_than_or_equal_to: 0, message: "must be positive" }
  validates :usd_amount_cents, numericality: { greater_than_or_equal_to: 100, message: "must be at least $1" }, allow_nil: true
  validates :quoted_usd_amount_cents, numericality: { greater_than_or_equal_to: 0, message: "must be positive" }, allow_nil: true

  include PublicActivity::Model
  tracked owner: proc { |controller, record| record.user || controller&.current_user }, event_id: proc { |controller, record| record.event.id }, only: [:create]

  WISE_ID_FORMAT = /\A\d+\z/
  before_validation(:normalize_wise_id)
  validates(:wise_id, format: { with: WISE_ID_FORMAT, message: "is not a valid Wise ID" }, allow_nil: true)
  validates(:wise_id, presence: true, if: :processed?)

  validates(:wise_recipient_id, presence: true, if: :processed?)

  ACH_COMPANY_ID = "453233521"
  # A refund's memo has the transfer's full Wise ID, or its last 4 digits,
  # e.g. "THE HACK FOUNDAT 2456663805" or "WISE INC 1679REFUND".
  REFUND_MEMO_WISE_ID_REGEX = /\d{4,}/

  def self.wise_ach?(canonical_transaction)
    source = canonical_transaction.transaction_source
    source.is_a?(RawColumnTransaction) && source.ach_company_id == ACH_COMPANY_ID
  end

  def self.refunded_wise_id_suffix(canonical_transaction)
    return unless wise_ach?(canonical_transaction)

    canonical_transaction.memo[REFUND_MEMO_WISE_ID_REGEX]
  end

  # How far a refund's amount can be from a transfer's and still look like its return.
  def self.return_amount_range(amount_cents)
    (amount_cents * 0.85).floor..(amount_cents * 1.15).ceil
  end

  after_create do
    generate_quote!

    create_canonical_pending_transaction!(
      event:,
      amount_cents: -quoted_usd_amount_cents,
      memo: "Wise to #{recipient_name} (#{Money.from_cents(amount_cents, currency).format} #{currency})",
      date: created_at
    )
  end

  after_update do
    canonical_pending_transaction.update(amount_cents: -usd_amount_cents) if saved_change_to_usd_amount_cents? && usd_amount_cents.present?
  end

  validates_presence_of :payment_for, :recipient_name, :recipient_email
  # Wise needs the recipient's date of birth. Only checked on create, since transfers sent before it was
  # required are saved again as they're processed.
  validates_presence_of :recipient_birthday, on: :create
  validate :recipient_birthday_is_valid_date, on: :create, if: -> { recipient_birthday.present? }
  validates_email_format_of :recipient_email, if: :recipient_email_changed?
  normalizes :recipient_email, with: ->(recipient_email) { recipient_email.strip.downcase }

  # Flowchart: https://www.figma.com/board/Hf3wy2qhR8rH9OAYUCrkoQ/Wise-transfer-flowchart?node-id=0-1&t=nBQqJBuASTxeCObj-1
  aasm timestamps: true, whiny_persistence: true do
    state :pending, initial: true
    state :approved
    state :rejected
    state :sent
    state :deposited
    state :failed

    event :mark_approved do
      transitions from: :pending, to: :approved
    end

    event :mark_rejected do
      after do |rejected_by = nil|
        canonical_pending_transaction.decline!
        payment_attempt.mark_rejected! if payment_attempt&.may_mark_rejected?
        create_activity(key: "wise_transfer.rejected", owner: rejected_by)
      end
      transitions from: [:pending, :approved], to: :rejected
    end

    event :mark_sent do
      after do
        canonical_pending_transaction.update(amount_cents: -usd_amount_cents)
        payment_attempt.mark_sent! if payment_attempt.present?
      end
      transitions from: [:approved], to: :sent
    end

    event :mark_deposited do
      transitions from: :sent, to: :deposited
      after do
        payment_attempt&.mark_successful!
      end
    end

    event :mark_failed do
      transitions from: [:sent, :deposited], to: :failed
      # Sent: Wise hasn't debited us, so the money is back straight away and a
      # reimbursement is cancelled on the spot. Ops confirm with `not_debited: true`.
      # Deposited: the money only comes back once Wise's refund is mapped. Pass
      # `refunded: true` when that's happening now, so only one email is sent.
      # (AASM passes these options as a positional hash, not keywords.)
      before do |_reason = nil, options = {}|
        if sent? && !options[:not_debited]
          raise ArgumentError, "Wise transfer ##{id} has been sent. Confirm that Wise hasn't debited us and won't, or map its outgoing transaction first and wait for the refund."
        end
      end
      after do |reason = nil, options = {}|
        cancelling_reimbursement = !debit_mapped? && reimbursement_payout_holding.present?

        if reimbursement_payout_holding.present?
          reimbursement_payout_holding.mark_failed! if reimbursement_payout_holding.may_mark_failed?
          deliver_after_commit(ReimbursementMailer.with(reimbursement_payout_holding:, reason:, cancelled: false).wise_transfer_failed) unless options[:refunded] || cancelling_reimbursement
        elsif payment_attempt.present?
          payment_attempt.mark_failed!(reason:)
        else
          deliver_after_commit(WiseTransferMailer.with(wise_transfer: self, reason:, returned: options[:refunded].present?).notify_failed)
        end
        create_activity(key: "wise_transfer.failed", owner: nil)

        update(return_reason: reason)
        canonical_pending_transaction.decline! unless canonical_pending_transaction.settled?

        cancel_reimbursement(reason, returned: false) if cancelling_reimbursement
      end
    end
  end

  def processed?
    sent? || deposited?
  end

  validates :amount_cents, numericality: { greater_than: 0, message: "must be positive!" }
  validates :usd_amount_cents, numericality: { less_than: 50_000_00, message: "must be less than $50,000" }, allow_nil: true

  alias_attribute :name, :recipient_name

  include HasHcbCode
  has_hcb_code TransactionGroupingEngine::Calculate::HcbCode::WISE_TRANSFER_CODE, persisted_only: true

  def admin_dropdown_description
    "#{usd_amount.format} (#{Money.from_cents(amount_cents, currency).format} #{currency}) to #{recipient_name} (#{recipient_email}) from #{event.name}"
  end

  def to_combobox_display
    "#{recipient_name} · #{Money.from_cents(usd_amount_cents_or_quoted).format}"
  end

  def combobox_sublabel
    sent = sent_at && "sent #{sent_at.strftime(sent_at.year == Time.current.year ? "%b %-d" : "%b %-d, %Y")}"
    ["Wise ID #{wise_id}", event.name, state_text, sent].compact.join(" · ")
  end

  def status_color
    if pending?
      :muted
    elsif approved?
      :info
    elsif sent?
      :info
    elsif rejected? || failed?
      :error
    elsif deposited?
      :success
    else
      :muted
    end
  end
  alias_method :state_color, :status_color

  def state_text
    aasm_state.humanize
  end

  def self.quote_connection
    Faraday.new url: "https://api.wise.com" do |f|
      f.request :json
      f.response :raise_error
      f.response :json
    end
  end

  def self.convert_usd_to_local(usd_amount, target_currency)
    return Money.from_cents(usd_amount.cents, target_currency) if target_currency == "USD"

    response = quote_connection.post("/v3/quotes", {
                                       sourceCurrency: "USD",
                                       targetCurrency: target_currency,
                                       sourceAmount: usd_amount.amount
                                     })

    Money.from_amount(usd_amount.amount * response.body["rate"], target_currency)
  end

  def self.generate_detailed_quote(initial_local_amount)
    response = quote_connection.post("/v3/quotes", {
                                       sourceCurrency: "USD",
                                       targetCurrency: initial_local_amount.currency.to_s,
                                       targetAmount: initial_local_amount.amount
                                     })

    payment_option = response.body["paymentOptions"].first
    price_after_all_fees = Money.from_amount(payment_option["sourceAmount"], "USD")
    fees = payment_option["price"]["items"]

    pay_in_fee = Money.from_amount(fees.find { |fee| fee["type"] == "PAYIN" }["value"]["amount"], "USD")
    unadjusted_fee_total = fees.sum { |fee| Money.from_amount(fee["value"]["amount"], "USD") }

    without_fees_usd_amount = price_after_all_fees - unadjusted_fee_total

    price_before_ach_fee = price_after_all_fees - pay_in_fee
    wise_ach_fee = 1.0017 # The Wise API doesn't show profile-specific payment methods like ACH, but the ACH fee is a standard 0.17% of the amount sent.

    with_fees_usd_amount = price_before_ach_fee * wise_ach_fee

    fees_usd_amount = with_fees_usd_amount - without_fees_usd_amount

    {
      initial_local_amount:,
      without_fees_usd_amount:,
      with_fees_usd_amount:,
      fees_usd_amount:
    }
  end

  def self.generate_quote(money)
    generate_detailed_quote(money)[:with_fees_usd_amount]
  end

  def estimated_usd_amount_cents
    @estimated_usd_amount_cents ||= WiseTransfer.generate_quote(Money.from_cents(amount_cents, currency)).cents
  end

  def usd_amount_cents_or_quoted
    usd_amount_cents || quoted_usd_amount_cents
  end

  def generate_quote!
    update!(quoted_usd_amount_cents: estimated_usd_amount_cents) unless quoted_usd_amount_cents.present?
  end

  def wise_url
    return nil unless wise_id.present?

    "https://wise.com/transactions/activities/by-resource/TRANSFER/#{CGI.escape(wise_id)}"
  end

  def mapped_refunds
    local_hcb_code.canonical_transactions.where("canonical_transactions.amount_cents > 0")
  end

  def refund_received?
    mapped_refunds.exists?
  end

  def duplicate_refund_warning
    refunds = mapped_refunds.to_a
    return nil if refunds.empty?

    "⚠️ Wise transfer ##{id} already has a refund mapped: #{refunds.map { |ct| "#{Money.from_cents(ct.amount_cents).format} (transaction ##{ct.id})" }.join(", ")}. Mapping this one too will count the return twice."
  end

  # Signs that a transaction isn't this transfer's refund. They're shown in the
  # mapping confirmation rather than enforced: refunds don't always look the
  # way we expect, and the admin mapping one is the one who has checked.
  def return_mapping_warnings(canonical_transaction)
    # Already mapped as a Wise return, which the mapping itself refuses.
    return [] if canonical_transaction.transaction_source_type == self.class.name

    hcb_code = canonical_transaction.local_hcb_code
    mapped_event = canonical_transaction.event
    amount_matches = usd_amount_cents.nil? || self.class.return_amount_range(canonical_transaction.amount_cents).cover?(usd_amount_cents)
    warnings = []

    warnings << "This transaction didn't come from Wise's ACH account." unless self.class.wise_ach?(canonical_transaction)
    warnings << "This transaction already has an HCB code (#{hcb_code.hcb_code}), which this will replace." if hcb_code && !hcb_code.unknown?
    warnings << "This transaction is mapped to #{mapped_event.name}, and this will move it to #{event.name}." if mapped_event && mapped_event != event
    warnings << "This transaction has already settled a pending transaction." if canonical_transaction.canonical_pending_settled_mapping.present?
    warnings << "#{canonical_transaction.amount.format} isn't within 15% of the #{usd_amount.format} this transfer sent." unless amount_matches

    warnings.map { |warning| "⚠️ #{warning}" } + [duplicate_refund_warning].compact
  end

  def settled_ledger_item
    canonical_pending_transaction&.ledger_item || local_hcb_code&.ledger_item
  end

  def can_cancel?
    pending?
  end

  def cancel!
    mark_rejected!
  end

  def debit_mapped?
    canonical_pending_transaction&.settled? || false
  end

  # `already_notified`: the report's user has been emailed about this failure
  # before, so they're only emailed again if the report is now cancelled.
  def cancel_reimbursement(reason, returned:, already_notified: false)
    payout_holding = reimbursement_payout_holding
    return if payout_holding.nil?

    ActiveRecord.after_all_transactions_commit do
      next if payout_holding.reload.reversed?

      cancelled = payout_holding.cancel_failed_payout

      if cancelled
        report = payout_holding.report
        Rails.error.handle do
          report.comments.create!(
            user: User.system_user,
            content: "This reimbursement report via a Wise transfer was cancelled because the transfer #{returned ? "was returned" : "failed to send"}: #{reason}\n\n" \
                     "The funds will be returned to #{report.event.name} within 1 business day. To reimburse these expenses again please create a new reimbursement report."
          )
        end
      end

      next if already_notified && !cancelled

      ReimbursementMailer.with(reimbursement_payout_holding: payout_holding, reason:, cancelled:, returned:).wise_transfer_failed.deliver_later
    end
  end

  private

  # Waits for the outermost transaction, so a failure that's rolled back emails nobody.
  def deliver_after_commit(mail)
    ActiveRecord.after_all_transactions_commit { mail.deliver_later }
  end

  def assign_ledger
    self.ledger = event&.ledger
  end

  WISE_ID_REGEXPS = [
    /wise\.com\/transactions\/activities\/by-resource\/transfer\/(\d+)/i,
    /wise\.com\/success\/transfer\/(\d+)/i
  ].freeze

  def normalize_wise_id
    return unless wise_id_changed? && wise_id.present?

    normalized = wise_id.strip

    if normalized =~ WISE_ID_FORMAT
      self.wise_id = normalized
      return
    end

    WISE_ID_REGEXPS.each do |regexp|
      match = regexp.match(normalized)

      if match
        self.wise_id = match[1]
        break
      end
    end
  end

end
