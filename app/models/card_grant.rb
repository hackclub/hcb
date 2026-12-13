# frozen_string_literal: true

# == Schema Information
#
# Table name: card_grants
#
#  id                         :bigint           not null, primary key
#  allow_reimbursement_report :boolean
#  allow_stripe_card          :boolean
#  amount_cents               :integer
#  banned_categories          :string
#  banned_merchants           :string
#  category_lock              :string
#  email                      :string           not null
#  expiration_at              :date             not null
#  instructions               :text
#  invite_message             :string
#  keyword_lock               :string
#  merchant_lock              :string
#  one_time_use               :boolean
#  pre_authorization_required :boolean          default(FALSE), not null
#  purpose                    :string
#  status                     :integer          default(0), not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  disbursement_id            :bigint
#  event_id                   :bigint           not null
#  sent_by_id                 :bigint           not null
#  stripe_card_id             :bigint
#  subledger_id               :bigint
#  user_id                    :bigint           not null
#
# Indexes
#
#  index_card_grants_on_disbursement_id  (disbursement_id) UNIQUE
#  index_card_grants_on_event_id         (event_id)
#  index_card_grants_on_sent_by_id       (sent_by_id)
#  index_card_grants_on_stripe_card_id   (stripe_card_id) UNIQUE
#  index_card_grants_on_subledger_id     (subledger_id) UNIQUE
#  index_card_grants_on_updated_at       (updated_at)
#  index_card_grants_on_user_id          (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (sent_by_id => users.id)
#  fk_rails_...  (stripe_card_id => stripe_cards.id)
#  fk_rails_...  (subledger_id => subledgers.id)
#  fk_rails_...  (user_id => users.id)
#
class CardGrant < ApplicationRecord
  include Hashid::Rails
  hashid_config salt: ""

  has_paper_trail

  include PublicIdentifiable
  set_public_id_prefix :cdg

  include Freezable
  include Commentable
  include HasPaperTrailHelpers

  belongs_to :event
  has_one :ledger, -> { where(primary: true) }, inverse_of: :card_grant
  after_create :create_ledger
  belongs_to :subledger, optional: true
  belongs_to :stripe_card, optional: true
  belongs_to :user, optional: true
  belongs_to :sent_by, class_name: "User"
  belongs_to :disbursement, optional: true
  has_many :disbursements, ->(record) { where(destination_subledger_id: record.subledger_id).or(where(source_subledger_id: record.subledger_id)) }, through: :event
  has_one :card_grant_setting, through: :event, required: true
  alias_method :setting, :card_grant_setting

  enum :status, { active: 0, canceled: 1, expired: 2, converted_to_reimbursement: 3 }, default: :active

  include AASM

  aasm column: :status, enum: true, whiny_persistence: true do
    state :active, initial: true
    state :canceled
    state :expired
    state :converted_to_reimbursement

    event :mark_canceled do
      transitions from: :active, to: :canceled
    end

    event :mark_expired do
      transitions from: :active, to: :expired
    end

    event :mark_converted_to_reimbursement do
      transitions from: :active, to: :converted_to_reimbursement
    end
  end

  has_one :pre_authorization
  has_one :reimbursement_report, class_name: "Reimbursement::Report"
  after_create :create_pre_authorization!, if: :pre_authorization_required?

  before_validation :create_card_grant_setting, on: :create
  before_validation :materialize_implicit_acceptance_method, on: :create
  before_validation :clear_card_only_options, on: :create, unless: :effective_allow_stripe_card

  before_validation do
    self.expiration_at ||= default_expiration_at
  end

  before_create :create_user
  before_create :create_subledger
  before_create :set_defaults
  after_create :transfer_money
  after_create_commit :send_email

  validates :disbursement, uniqueness: true, allow_nil: true
  validates :stripe_card, uniqueness: true, allow_nil: true
  validates :subledger, uniqueness: true, allow_nil: true

  MAX_EXPIRATION_DATE = 2.years
  validates :expiration_at, comparison: { less_than_or_equal_to: :max_expiration_at }, if: :expiration_at_changed?

  validates_email_format_of :email, if: :email_changed?
  normalizes :email, with: ->(email) { email.presence&.strip&.downcase }

  # A grant's balance is its ledger's balance. The legacy figure
  # (Subledger#legacy_balance_cents) is only kept so
  # Ledger::AssertCorrectLedgerBalancesJob can compare the two.
  delegate :balance_cents, to: :ledger
  # Validation would query the balance on every save, and on create it runs
  # before the ledger exists.
  monetize :balance_cents, disable_validation: true

  serialize :merchant_lock, coder: CommaSeparatedCoder # convert comma-separated merchant list to an array
  serialize :category_lock, coder: CommaSeparatedCoder
  serialize :banned_merchants, coder: CommaSeparatedCoder
  serialize :banned_categories, coder: CommaSeparatedCoder

  validates_presence_of :amount_cents, :email
  validates :amount_cents, numericality: { greater_than: 0, message: "can't be zero!" }, on: :create, integer_column: true
  validate :at_least_one_acceptance_method

  MAXIMUM_PURPOSE_LENGTH = 30
  validates :purpose, length: { maximum: MAXIMUM_PURPOSE_LENGTH }

  # mirrors `#suspected_fraud?`
  scope :suspected_fraud, -> {
    joins(:pre_authorization, :card_grant_setting)
      .where(card_grant_pre_authorizations: { aasm_state: "fraudulent" }, card_grant_settings: { block_suspected_fraud: true })
  }
  scope :not_suspected_fraud, -> { where.not(id: suspected_fraud) }

  scope :not_activated, -> { active.where(stripe_card_id: nil) }
  scope :activated, -> { active.where.not(stripe_card_id: nil) }

  scope :accepted, -> { active.not_suspected_fraud.joins(:stripe_card).merge(StripeCard.active) }
  scope :frozen, -> { active.not_suspected_fraud.joins(:stripe_card).merge(StripeCard.where(stripe_status: "inactive")) }
  scope :returned, -> { canceled.where.missing(:reimbursement_report) }

  # statuses shown in the status filter that each map to their scope
  FILTERABLE_STATES = {
    "not_activated"              => "Invited",
    "accepted"                   => "Active",
    "frozen"                     => "Frozen",
    "suspected_fraud"            => "Fraudulent",
    "expired"                    => "Expired",
    "returned"                   => "Returned",
    "converted_to_reimbursement" => "Converted to reimbursement"
  }.freeze

  scope :filter_by_state, ->(state) {
    if FILTERABLE_STATES.key?(state)
      public_send(state)
    else
      all
    end
  }
  scope :search, ->(q) { joins(:user).where("users.full_name ILIKE :query OR card_grants.email ILIKE :query OR card_grants.purpose ILIKE :query", query: "%#{User.sanitize_sql_like(q)}%") }
  scope :public_search, ->(q) { joins(:user).where("users.preferred_name ILIKE :query OR card_grants.purpose ILIKE :query", query: "%#{User.sanitize_sql_like(q)}%") }
  scope :expired_before, ->(date) { where("card_grants.expiration_at < ?", date) }
  scope :expires_on, ->(date) { where("card_grants.expiration_at = DATE(?)", date) }

  monetize :amount_cents

  delegate :name, to: :user

  def state
    if suspected_fraud?
      "error"
    elsif converted_to_reimbursement?
      "success"
    elsif canceled? || expired?
      "muted"
    elsif pending_invite?
      "info"
    elsif stripe_card.frozen? || stripe_card.inactive?
      "warning"
    else
      "success"
    end
  end

  def state_text
    if suspected_fraud?
      "Fraudulent"
    elsif converted_to_reimbursement?
      "Converted to reimbursement"
    elsif canceled?
      "Returned"
    elsif expired?
      "Expired"
    elsif pending_invite?
      "Invited"
    elsif stripe_card.frozen? || stripe_card.inactive?
      "Frozen"
    else
      "Active"
    end
  end

  def status_badge_type
    s = state.to_sym
    return :success if s == :success
    return :error if [:muted, :error].include?(s)
    return :warning if s == :info

    :muted
  end

  # An unset (NULL) acceptance method inherits the event-level default, mirroring
  # how merchant/category locks fall back to the setting.
  def effective_allow_stripe_card
    return allow_stripe_card unless allow_stripe_card.nil?
    return setting.allow_stripe_card unless setting.nil?

    CardGrantSetting.column_defaults["allow_stripe_card"]
  end

  def effective_allow_reimbursement_report
    return allow_reimbursement_report unless allow_reimbursement_report.nil?
    return setting.allow_reimbursement_report unless setting.nil?

    CardGrantSetting.column_defaults["reimbursement_conversions_enabled"]
  end

  def suspected_fraud?
    pre_authorization.present? && card_grant_setting.block_suspected_fraud? && pre_authorization.fraudulent?
  end

  def pending_invite?
    active? && stripe_card.nil?
  end

  def topup!(amount_cents:, topped_up_by: sent_by)
    raise ArgumentError.new("Topups must be positive.") unless amount_cents.positive?

    custom_memo = "Topup of grant to #{user.name}"

    ActiveRecord::Base.transaction do
      update!(amount_cents: self.amount_cents + amount_cents)
      disbursement = DisbursementService::Create.new(
        source_event_id: event_id,
        destination_event_id: event_id,
        name: custom_memo,
        amount: amount_cents / 100.0,
        destination_subledger_id: subledger_id,
        requested_by_id: topped_up_by.id,
        transfer_type: "transfer",
        source_transaction_category_slug: "grants",
        destination_transaction_category_slug: "grants",
        category_assignment_strategy: "automatic"
      ).run

      disbursement.incoming_disbursement.local_hcb_code.update_custom_memo!(custom_memo)
      disbursement.outgoing_disbursement.local_hcb_code.update_custom_memo!(custom_memo)
    end
  end

  def withdraw!(amount_cents:, withdrawn_by: sent_by)
    raise ArgumentError, "Card grant should have a non-zero balance." if balance.zero?
    raise ArgumentError, "Card grant should have more money than being withdrawn." if amount_cents > balance.amount * 100

    custom_memo = "Withdrawal from grant to #{user.name}"

    ActiveRecord::Base.transaction do
      update!(amount_cents: self.amount_cents - amount_cents)
      disbursement = DisbursementService::Create.new(
        source_event_id: event_id,
        destination_event_id: event_id,
        name: custom_memo,
        amount: amount_cents / 100.0,
        source_subledger_id: subledger_id,
        requested_by_id: withdrawn_by.id,
        transfer_type: "transfer",
        source_transaction_category_slug: "grants",
        destination_transaction_category_slug: "grants",
        category_assignment_strategy: "automatic"
      ).run

      disbursement.incoming_disbursement.local_hcb_code.update_custom_memo!(custom_memo)
      disbursement.outgoing_disbursement.local_hcb_code.update_custom_memo!(custom_memo)
    end
  end

  def topup_disbursements
    Disbursement.where(destination_subledger_id: subledger.id).where.not(id: disbursement_id)
  end

  def withdrawal_disbursements
    Disbursement.where(source_subledger_id: subledger.id)
  end

  def visible_hcb_codes
    ((stripe_card&.local_hcb_codes || []) + topup_disbursements.map(&:local_hcb_code) + withdrawal_disbursements.map(&:local_hcb_code)).sort_by(&:created_at).reverse
  end

  def expire!
    hcb_user = User.system_user
    cancel!(hcb_user, expired: true)
  end

  def zero!(custom_memo: "Return of funds from grant to #{user.name}", requested_by: User.system_user, allow_topups: false)
    raise ArgumentError, "Card grant should have a non-zero balance." if balance.zero?
    raise ArgumentError, "Card grant should have a positive balance." unless balance.positive? || allow_topups

    return topup!(amount_cents: balance.cents * -1, topped_up_by: requested_by) if balance.negative?

    disbursement = DisbursementService::Create.new(
      source_event_id: event_id,
      destination_event_id: event_id,
      name: custom_memo,
      amount: balance.amount,
      source_subledger_id: subledger_id,
      requested_by_id: requested_by.id,
      transfer_type: "transfer",
      source_transaction_category_slug: "grants",
      destination_transaction_category_slug: "grants",
      category_assignment_strategy: "automatic"
    ).run
    disbursement.incoming_disbursement.local_hcb_code.update_custom_memo!(custom_memo)
    disbursement.outgoing_disbursement.local_hcb_code.update_custom_memo!(custom_memo)
  end

  def cancel!(canceled_by = User.system_user, expired: false)
    raise ArgumentError, "Grant is already #{status}" unless active?

    return_remaining_balance!(requested_by: canceled_by, reason: expired ? "expired" : "canceled")

    expired ? mark_expired! : mark_canceled!

    stripe_card&.cancel!(canceled_by:)
  end

  def create_stripe_card(ip_address)
    self.with_lock do
      return if stripe_card.present? || !active?

      begin
        self.stripe_card = StripeCardService::Create.new(
          card_type: "virtual",
          event_id:,
          current_user: user,
          ip_address:,
          subledger:,
        ).run

        save!
      rescue Stripe::InvalidRequestError, Errors::StripeInvalidNameError => e
        raise e.class, "This card could not be activated: #{e.message}"
      end
    end
  end

  def allowed_merchants
    (merchant_lock + (setting&.merchant_lock || [])).uniq
  end

  def disallowed_merchants
    (banned_merchants + (setting&.banned_merchants || [])).uniq
  end

  def allowed_merchant_names
    names = allowed_merchants.map { |merchant_id| YellowPages::Merchant.lookup(network_id: merchant_id).name }
    unnamed_count = names.count(&:nil?)

    names.compact.uniq.tap do |named|
      named << "#{unnamed_count} unnamed #{"merchant".pluralize(unnamed_count)}" if unnamed_count.positive?
    end
  end

  def allowed_categories
    (category_lock + (setting&.category_lock || [])).uniq
  end

  def disallowed_categories
    (banned_categories + (setting&.banned_categories || [])).uniq
  end

  def allowed_category_names
    allowed_categories.map { |category| YellowPages::Category.lookup(key: category).name || "#{category}*" }.uniq
  end

  def keyword_lock
    super || setting&.keyword_lock
  end

  def default_expiration_at
    (created_at || Time.current) + CardGrantSetting.expiration_preferences[card_grant_setting&.expiration_preference || "1 year"].days
  end

  # The latest expiration a grant may have, measured from when it was created
  # so that extending a grant can't keep it alive indefinitely.
  def max_expiration_at
    (created_at || Time.current).to_date + MAX_EXPIRATION_DATE
  end

  def last_time_change_to(...)
    versions.where_object_changes_to(...).last&.created_at
  end

  def convert_to_reimbursement_report!(accepted_by: User.system_user)
    report = with_lock do
      raise ArgumentError, "Grant is already #{status}" unless active?
      raise ArgumentError, "card grant should have a non-zero balance" if balance.zero?
      raise ArgumentError, "card grant should have a positive balance" unless balance.positive?

      maximum_amount_cents = balance.cents

      return_remaining_balance!(requested_by: accepted_by, reason: "converted")

      mark_converted_to_reimbursement!

      event.reimbursement_reports.create!(
        user:,
        report_name: "Reimbursement for #{purpose.presence || "previously issued card grant"}",
        maximum_amount_cents:,
        inviter: sent_by,
        card_grant: self
      )
    end

    stripe_card&.cancel!(canceled_by: accepted_by)

    report
  end

  private

  def create_card_grant_setting
    CardGrantSetting.find_or_create_by!(event_id:)
  end

  def create_user
    self.user = User.create_with(creation_method: :card_grant).find_or_create_by!(email:)
  end

  def create_subledger
    self.subledger = event.subledgers.create!
  end

  def transfer_money
    self.disbursement = DisbursementService::Create.new(
      source_event_id: event_id,
      destination_event_id: event_id,
      name: "Grant to #{user.email}",
      amount: amount.amount,
      requested_by_id: sent_by_id,
      destination_subledger_id: subledger_id,
      transfer_type: "transfer",
      source_transaction_category_slug: "grants",
      destination_transaction_category_slug: "grants",
      category_assignment_strategy: "automatic"
    ).run
    save!
  end

  def send_email
    CardGrantMailer.with(card_grant: self).card_grant_notification.deliver_later
  end

  def set_defaults
    # If it's blank, allow it to continue being blank. This likely means the
    # user explicitly cleared the field in the UI.
    # However, if it's `nil`, then use the default from the setting. The field
    # was likely left unset via the API.
    if self.invite_message.nil?
      self.invite_message = setting.invite_message
    end
  end

  # If one acceptance method is explicitly disabled while the other is left NULL
  # (inheriting from the event setting), materialize the inherited value so a
  # later event-setting toggle can't strand this pending grant with neither method.
  def materialize_implicit_acceptance_method
    if allow_stripe_card == false && allow_reimbursement_report.nil?
      self.allow_reimbursement_report = effective_allow_reimbursement_report
    elsif allow_reimbursement_report == false && allow_stripe_card.nil?
      self.allow_stripe_card = effective_allow_stripe_card
    end
  end

  # One-time use and pre-authorization only apply to virtual cards.
  def clear_card_only_options
    self.one_time_use = false
    self.pre_authorization_required = false
  end

  def return_remaining_balance!(requested_by:, reason:)
    zero!(custom_memo: "Returning #{reason} grant to #{user.name}", requested_by:) if balance > 0
  end

  def at_least_one_acceptance_method
    unless effective_allow_stripe_card || effective_allow_reimbursement_report
      errors.add(:base, "At least one acceptance method (virtual card or reimbursement report) must be enabled")
    end
  end

end
