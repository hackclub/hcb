# frozen_string_literal: true

# == Schema Information
#
# Table name: stripe_cards
#
#  id                                    :bigint           not null, primary key
#  canceled_at                           :datetime
#  cancellation_reason                   :string
#  card_type                             :integer          default(0), not null
#  cash_withdrawal_enabled               :boolean          default(FALSE)
#  expiration_reminder_sent_at           :datetime
#  initially_activated                   :boolean          default(FALSE), not null
#  is_platinum_april_fools_2023          :boolean
#  last4                                 :text
#  lost_in_shipping                      :boolean          default(FALSE)
#  name                                  :string
#  purchased_at                          :datetime
#  replacement_reason                    :string
#  spending_limit_amount                 :integer
#  spending_limit_interval               :integer
#  stripe_brand                          :text
#  stripe_exp_month                      :integer
#  stripe_exp_year                       :integer
#  stripe_shipping_address_city          :text
#  stripe_shipping_address_country       :text
#  stripe_shipping_address_line1         :text
#  stripe_shipping_address_line2         :text
#  stripe_shipping_address_postal_code   :text
#  stripe_shipping_address_state         :text
#  stripe_shipping_name                  :text
#  stripe_status                         :text
#  created_at                            :datetime         not null
#  updated_at                            :datetime         not null
#  event_id                              :bigint           not null
#  last_frozen_by_id                     :bigint
#  replacement_for_id                    :bigint
#  stripe_card_personalization_design_id :integer
#  stripe_cardholder_id                  :bigint           not null
#  stripe_id                             :text
#  subledger_id                          :bigint
#
# Indexes
#
#  index_stripe_cards_on_event_id              (event_id)
#  index_stripe_cards_on_last_frozen_by_id     (last_frozen_by_id)
#  index_stripe_cards_on_replacement_for_id    (replacement_for_id)
#  index_stripe_cards_on_stripe_cardholder_id  (stripe_cardholder_id)
#  index_stripe_cards_on_stripe_id             (stripe_id) UNIQUE
#  index_stripe_cards_on_subledger_id          (subledger_id) UNIQUE
#  index_stripe_cards_on_updated_at            (updated_at)
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (last_frozen_by_id => users.id)
#  fk_rails_...  (stripe_cardholder_id => stripe_cardholders.id)
#
class StripeCard < ApplicationRecord
  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  include Freezable
  set_public_id_prefix :crd

  include HasStripeDashboardUrl
  has_stripe_dashboard_url "issuing/cards", :stripe_id

  has_paper_trail

  # Activities are logged by hand from `freeze!`, `defrost!`, `cancel!` and
  # StripeCardService::Create. Cards are saved on every Stripe sync, so
  # `tracked` callbacks would flood the feed.
  include PublicActivity::Model

  validate :within_card_limit, on: :create
  validates :subledger, uniqueness: true, allow_nil: true

  after_create_commit :notify_user

  scope :deactivated, -> { where.not(stripe_status: "active") }
  scope :canceled, -> { where(stripe_status: "canceled") }
  scope :frozen, -> { where(stripe_status: "inactive", initially_activated: true) }
  scope :active, -> { where(stripe_status: "active") }
  scope :inactive, -> { where(stripe_status: "inactive", initially_activated: false) }
  scope :platinum, -> { where(is_platinum_april_fools_2023: true) }

  scope :on_main_ledger, -> { where(subledger_id: nil) }

  belongs_to :event
  belongs_to :subledger, optional: true
  belongs_to :stripe_cardholder
  belongs_to :last_frozen_by, class_name: "User", optional: true
  belongs_to :replacement_for, class_name: "StripeCard", optional: true
  belongs_to :personalization_design, foreign_key: "stripe_card_personalization_design_id", class_name: "StripeCard::PersonalizationDesign", optional: true
  validates_presence_of :stripe_card_personalization_design_id, unless: -> { self.virtual? }, on: :create
  has_many :replacements, class_name: "StripeCard", foreign_key: :replacement_for_id, inverse_of: :replacement_for
  has_one :replacement, -> { order(created_at: :desc) }, class_name: "StripeCard", foreign_key: :replacement_for_id
  alias_method :cardholder, :stripe_cardholder
  has_one :user, through: :stripe_cardholder
  has_many :stripe_authorizations
  has_many :card_charges
  alias_method :authorizations, :stripe_authorizations
  alias_method :transactions, :stripe_authorizations
  alias_attribute :platinum, :is_platinum_april_fools_2023

  has_one :card_grant, required: false

  alias_attribute :last_four, :last4

  enum :card_type, { virtual: 0, physical: 1 }
  enum :spending_limit_interval, { daily: 0, weekly: 1, monthly: 2, yearly: 3, per_authorization: 4, all_time: 5 }
  # https://docs.stripe.com/issuing/cards/replacements
  enum :replacement_reason, { expired: "expired", damaged: "damaged", lost: "lost", stolen: "stolen", fulfillment_error: "fulfillment_error" }, prefix: :replaced_for, validate: { allow_nil: true }
  # Stripe's reasons (https://docs.stripe.com/api/issuing/cards/object#issuing_card_object-cancellation_reason),
  # plus `expired` for cards StripeCard::ExpirationJob cancels
  enum :cancellation_reason, { expired: "expired", lost: "lost", stolen: "stolen", design_rejected: "design_rejected" }, prefix: :canceled_as, validate: { allow_nil: true }
  STRIPE_CANCELLATION_REASONS = %w[lost stolen design_rejected].freeze

  delegate :stripe_name, to: :stripe_cardholder

  validates_uniqueness_of :stripe_id

  validates_presence_of :stripe_shipping_address_city,
                        :stripe_shipping_address_country,
                        :stripe_shipping_address_line1,
                        :stripe_shipping_address_postal_code,
                        :stripe_shipping_name,
                        unless: -> { self.virtual? }

  validates_presence_of :stripe_cardholder_id,
                        :card_type,
                        :stripe_id,
                        :stripe_brand,
                        :stripe_exp_month,
                        :stripe_exp_year,
                        :last4,
                        :stripe_status,
                        if: -> { self.stripe_id.present? }

  validates :replacement_reason, presence: true, if: :replacement_for_id?, on: :create
  validate :only_physical_cards_can_be_lost_in_shipping
  validate :only_physical_cards_can_have_personalization_design
  validate :personalization_design_must_be_of_the_same_event
  validates_length_of :name, maximum: 40

  before_save do
    self.canceled_at = Time.now if stripe_status_changed?(to: "canceled")
  end

  def self.cards_in_shipping
    physical.where.not(stripe_status: "canceled")
            .where(initially_activated: false)
            .includes(:user, :event)
            .reject { |c| c.stripe_obj[:shipping][:status] == "delivered" || c.shipping_eta&.past? }
  end

  def full_card_number
    secret_details[:number]
  end

  def cvc
    secret_details[:cvc]
  end

  def url
    Rails.error.unexpected "StripeCard#url used"
    "/stripe_cards/#{hashid}"
  end

  def popover_path
    "/stripe_cards/#{hashid}?frame=true"
  end

  def formatted_card_number
    return hidden_card_number_with_last_four unless virtual?

    full_card_number.scan(/.{4}/).join(" ")
  end

  def hidden_card_number
    "•••• •••• •••• ••••"
  end

  def hidden_cvc
    "•••"
  end

  def hidden_card_number_with_last_four
    return hidden_card_number unless initially_activated?

    "•••• •••• •••• #{last4}"
  end

  # Grant cards keep their charges on the card grant's ledger rather than the
  # event's.
  def ledger
    card_grant&.ledger || event.ledger
  end

  # This card's charges as the card page lists them. Narrowing to one card has
  # no expression in Ledger::Query, so it chains onto the executed relation. The
  # charges go in as a relation, which lands as an IN (subquery) rather than a
  # list of ids to carry around.
  def ledger_items
    Ledger::Query.new({ linked_object_type: "CardCharge" })
                 .execute(ledgers: [ledger])
                 .where(linked_object_id: card_charges.select(:id))
  end

  # Summing the same rows the card page lists keeps a charge counted through
  # its whole life: Stripe closes an authorization the moment the merchant
  # captures it, but the settled transaction only arrives with the next import,
  # and for that stretch the pending-or-settled Stripe status had it as neither.
  # Declined and released items carry a zero amount, so they add nothing.
  def total_spent
    ledger_items.sum(:amount_cents).abs
  end

  def status_text
    return "Frozen" if stripe_status == "inactive" && initially_activated?

    stripe_status.humanize
  end

  alias :state_text :status_text

  def status_badge_type
    s = stripe_status.to_sym
    return :success if s == :active
    return :error if s == :deleted
    return :warning if s == :inactive && !initially_activated?

    :muted
  end

  def state
    status_badge_type
  end

  def freeze!(frozen_by: User.system_user)
    # Re-freezing must not change who froze the card
    return if frozen?

    StripeService::Issuing::Card.update(self.stripe_id, status: :inactive)
    @stripe_obj = nil # sync the status we just set, not a copy fetched earlier
    sync_from_stripe!
    self.last_frozen_by = frozen_by
    save!
    record_activity("frozen", owner: frozen_by) if frozen?
  end

  # Activating a physical card for the first time also goes through here.
  # That isn't an unfreeze, so the activation flows pass `log_activity: false`.
  def defrost!(defrosted_by: nil, log_activity: true)
    was_frozen = frozen?

    StripeService::Issuing::Card.update(self.stripe_id, status: :active)
    @stripe_obj = nil # sync the status we just set, not a copy fetched earlier
    sync_from_stripe!
    save!
    record_activity("defrosted", owner: defrosted_by) if log_activity && was_frozen && active?
    card_grant.update(one_time_use: false) if card_grant&.one_time_use
  end

  def cancel!(canceled_by: nil, cancellation_reason: nil, log_activity: true)
    was_canceled = canceled?
    cancellation_reason = cancellation_reason&.to_s
    stripe_reason = cancellation_reason if STRIPE_CANCELLATION_REASONS.include?(cancellation_reason)

    StripeService::Issuing::Card.update(self.stripe_id, { status: :canceled, cancellation_reason: stripe_reason }.compact)
    @stripe_obj = nil # sync the status we just set, not a copy fetched earlier
    sync_from_stripe!
    self.cancellation_reason = cancellation_reason if cancellation_reason
    save!
    # Cancelling the grant cancels this card again, which logs nothing
    # because it's already cancelled. Log only once the grant is cancelled,
    # so a failed grant cancel leaves no "cancelled" activity behind.
    card_grant.cancel!(canceled_by || User.system_user) if card_grant&.active?
    record_activity("cancelled", owner: canceled_by) if log_activity && !was_canceled && canceled?
  end

  # Activates a card once it's arrived. A replacement takes over from the card it
  # replaces, canceling it, and keeps any freeze on it, so activating a
  # replacement can't undo a freeze put on the card it replaces.
  def activate!(frozen_by: nil, activated_by: nil)
    # Read before the card this replaces is canceled, which ends its freeze
    frozen_by ||= effective_frozen_by
    predecessor = replacement_for

    if predecessor && !predecessor.canceled?
      # Stripe cancels the card a replacement replaces once the replacement is
      # active, as a virtual replacement is from the start
      predecessor.refresh_from_stripe! if active?

      unless predecessor.canceled?
        begin
          predecessor.cancel!(canceled_by: activated_by)
        rescue Stripe::InvalidRequestError
          predecessor.refresh_from_stripe!
        end
      end
    end

    update!(initially_activated: true)

    if frozen_by.nil?
      # Turning a card on for the first time isn't an unfreeze
      defrost!(log_activity: false) unless active?
    elsif frozen?
      update!(last_frozen_by: frozen_by)
    else
      freeze!(frozen_by:)
    end
  end

  # Who froze this card, if it's frozen or will be once it's activated. A
  # replacement that hasn't been activated yet takes on the freeze of the card
  # it replaces (see #activate!), so that freeze applies to it too. A card frozen
  # without a record of who froze it (like from the Stripe dashboard) counts as
  # frozen by the system user, so the freeze isn't dropped.
  def effective_frozen_by
    return last_frozen_by || User.system_user if frozen?
    return if initially_activated? || canceled?
    # Frozen before it was activated, or ordered to replace a frozen card
    return last_frozen_by if last_frozen_by.present?

    replacement_for.effective_frozen_by if replacement_for && !replacement_for.canceled?
  end

  def refresh_from_stripe!
    @stripe_obj = nil
    sync_from_stripe!
    save!
  end

  def frozen?
    initially_activated? && stripe_status == "inactive"
  end

  def active?
    stripe_status == "active"
  end

  def inactive?
    !initially_activated? && stripe_status == "inactive"
  end

  def canceled?
    stripe_status == "canceled"
  end

  include ActiveModel::AttributeMethods
  alias_attribute :address_line1, :stripe_shipping_address_line1
  alias_attribute :address_line2, :stripe_shipping_address_line2
  alias_attribute :address_city, :stripe_shipping_address_city
  alias_attribute :address_state, :stripe_shipping_address_state
  alias_attribute :address_country, :stripe_shipping_address_country
  alias_attribute :address_postal_code, :stripe_shipping_address_postal_code

  def stripe_obj
    @stripe_obj ||= ::Stripe::Issuing::Card.retrieve(id: stripe_id)
  rescue => e
    OpenStruct.new(
      number: "XXXX",
      cvc: "XXX",
      created: Time.now.utc.to_i,
      shipping: OpenStruct.new(
        status: "delivered",
        carrier: "USPS",
        eta: 2.weeks.ago,
        tracking_number: "12345678s9"
      )
    )
  end

  def secret_details
    @secret_details ||= ::Stripe::Issuing::Card.retrieve(id: stripe_id, expand: ["cvc", "number"])
  rescue => e
    OpenStruct.new({ number: "XXXX", cvc: "XXX" })
  end

  def shipping_has_tracking?
    stripe_obj&.shipping&.tracking_number&.present?
  end

  def shipping_eta
    return unless (stripe_eta = stripe_obj&.shipping&.eta)

    # We've found Stripe's ETA for USPS standard is fairly inaccurate. So, I'm
    # padding their estimate to set more realistic expectations for our users.
    Time.at(stripe_eta) + 2.days
  end

  def sync_from_stripe!
    if stripe_obj[:deleted]
      self.stripe_status = "deleted"
      return self
    end
    self.stripe_id = stripe_obj[:id]
    self.stripe_brand = stripe_obj[:brand]
    self.stripe_exp_month = stripe_obj[:exp_month]
    self.stripe_exp_year = stripe_obj[:exp_year]
    self.last4 = stripe_obj[:last4]
    self.stripe_status = stripe_obj[:status]
    self.card_type = stripe_obj[:type]
    # Physical cards issued before ~2024-03-26 have no personalization design on
    # Stripe; their design was backfilled locally, so don't overwrite it with nil.
    if physical? && stripe_obj[:personalization_design].present?
      self.stripe_card_personalization_design_id = StripeCard::PersonalizationDesign.find_by(stripe_id: stripe_obj[:personalization_design])&.id
    end

    if stripe_obj[:status] == "active"
      self.initially_activated = true
    elsif stripe_obj[:status] == "inactive" && !self.initially_activated
      self.initially_activated = false
    end

    if stripe_obj[:shipping]
      if ["returned", "failure"].include?(stripe_obj[:shipping][:status]) && !lost_in_shipping?
        self.lost_in_shipping = true
        StripeCardMailer.with(card_id: self.id).lost_in_shipping.deliver_later

        # force a refresh of the cache; otherwise, the card will be marked as
        # lost in shipping again since stripe_obj is cached
        @stripe_obj = nil
        self.cancel!(log_activity: false)

        # `cancel!` calls `sync_from_stripe!`, so there is no need to continue.
        # Changes picked up from Stripe never log activities.
        return self
      end
      self.stripe_shipping_address_city = stripe_obj[:shipping][:address][:city]
      self.stripe_shipping_address_country = stripe_obj[:shipping][:address][:country]
      self.stripe_shipping_address_line1 = stripe_obj[:shipping][:address][:line1]
      self.stripe_shipping_address_postal_code = stripe_obj[:shipping][:address][:postal_code]
      self.stripe_shipping_address_line2 = stripe_obj[:shipping][:address][:line2]
      self.stripe_shipping_address_state = stripe_obj[:shipping][:address][:state]
      self.stripe_shipping_name = stripe_obj[:shipping][:name]
    end

    spending_limits = stripe_obj[:spending_controls][:spending_limits]
    if spending_limits.any?
      self.spending_limit_interval = spending_limits.first[:interval]
      self.spending_limit_amount = spending_limits.first[:amount]
    end

    if stripe_obj[:replacement_for]
      self.replacement_for = StripeCard.find_by(stripe_id: stripe_obj[:replacement_for])
      # Skip values Stripe adds later, which would fail validation and drop the whole sync
      self.replacement_reason = stripe_obj[:replacement_reason] if self.class.replacement_reasons.key?(stripe_obj[:replacement_reason])
    end

    # Stripe only knows some reasons, so this keeps ones recorded here (like `expired`)
    self.cancellation_reason = stripe_obj[:cancellation_reason] if self.class.cancellation_reasons.key?(stripe_obj[:cancellation_reason])

    self
  end

  def canonical_transactions
    @canonical_transactions ||= CanonicalTransaction.stripe_transaction.where("raw_stripe_transactions.stripe_transaction->>'card' = ?", stripe_id)
  end

  def all_hcb_codes
    canonical_transaction_hcb_codes + canonical_pending_transaction_hcb_codes
  end

  def local_hcb_codes
    @local_hcb_codes ||= ::HcbCode.where(hcb_code: all_hcb_codes).includes(:tags)
  end

  def remote_shipping_status
    return nil if virtual?

    stripe_obj[:shipping][:status]
  end

  def canonical_pending_transaction_hcb_codes
    CanonicalPendingTransaction.joins(:raw_pending_stripe_transaction)
                               .where("raw_pending_stripe_transactions.stripe_transaction->'card'->>'id' = ?", stripe_id)
                               .pluck(:hcb_code)
  end

  def active_spending_control
    return @active_spending_control if defined?(@active_spending_control)

    @active_spending_control = event.organizer_positions.find_by(user:)&.active_spending_control
  end

  def balance_available
    if subledger.present?
      subledger.card_grant.balance_cents
    elsif active_spending_control
      [active_spending_control.balance_cents, event.balance_available_v2_cents].min
    else
      event.balance_available_v2_cents
    end
  end

  def expires_on
    return if stripe_exp_year.blank? || stripe_exp_month.blank?

    Date.new(stripe_exp_year, stripe_exp_month, 1).end_of_month
  end

  def expired?
    expires_on.present? && Date.current > expires_on
  end

  def canceled_for_expiration?
    canceled? && canceled_as_expired? && !replacements.where(replacement_reason: %w[lost stolen]).exists?
  end

  def live_replacement?
    replacement.present? && !replacement.canceled?
  end

  def expiration_replacement_window
    return if expires_on.nil?

    (expires_on - 3.months)..(expires_on + 6.months)
  end

  def replaceable_for_expiration?
    return false unless expiration_replacement_window&.cover?(Date.current)
    return false unless initially_activated?
    return false if card_grant.present?
    return false if canceled? && !canceled_for_expiration?
    # Once replaced, this card's number lives on in the replacement, which may
    # since have been reported lost or stolen. A replacement that was canceled
    # before it was ever activated (like one lost in shipping) doesn't count,
    # unless it was ordered because this card was lost or stolen.
    return false if replacements.where.not(stripe_status: "canceled")
                                .or(replacements.where(initially_activated: true))
                                .or(replacements.where(replacement_reason: %w[lost stolen]))
                                .exists?

    true
  end

  def replacement_shipping_address_source
    if !stripe_cardholder.default_billing_address?
      stripe_cardholder
    elsif address_line1.present? && address_country == "US"
      self
    end
  end

  def ephemeral_key(nonce:, stripe_version: "2020-03-02")
    Stripe::EphemeralKey.create({ nonce:, issuing_card: stripe_id }, { stripe_version: })
  end

  # `owner` defaults to HCB. It's looked up only when tracking is on, so
  # callers that never log don't need the system user to exist. This runs
  # after the card has changed on Stripe and here, so a failure is reported
  # rather than raised; otherwise the caller would say the change failed.
  def record_activity(action, owner:)
    return unless public_activity_enabled?

    Rails.error.handle do
      create_activity(key: "stripe_card.#{action}", owner: owner || User.system_user, recipient: user, event_id:)
    end
  end

  private

  def canonical_transaction_hcb_codes
    @canonical_transaction_hcb_codes ||= canonical_transactions.pluck(:hcb_code)
  end

  def notify_user
    if virtual? && card_grant.nil?
      StripeCardMailer.with(card_id: self.id).virtual_card_ordered.deliver_later
    elsif physical?
      StripeCardMailer.with(card_id: self.id).physical_card_ordered.deliver_later
    end
  end

  def only_physical_cards_can_be_lost_in_shipping
    if !physical? && lost_in_shipping?
      errors.add(:lost_in_shipping, "can only be true for physical cards")
    end
  end

  def only_physical_cards_can_have_personalization_design
    if !physical? && personalization_design.present?
      errors.add(:personalization_design, "can only be add to for physical cards")
    end
  end

  def personalization_design_must_be_of_the_same_event
    if personalization_design&.event.present? && personalization_design.event != event
      errors.add(:personalization_design, "must be of the same event")
    end
  end

  def within_card_limit
    return if subledger.present?

    # card grants don't count against the limit, hence the subledger_id: nil check
    user_cards_today = user.stripe_cards.where(subledger_id: nil, created_at: 1.day.ago..).count
    event_cards_today = event.stripe_cards.where(subledger_id: nil, created_at: 1.day.ago..).count

    if user_cards_today > 20
      errors.add(:base, "Your account has been rate-limited from creating new cards. Please try again tomorrow; for help, email hcb@hackclub.com.")
    end

    if event_cards_today > 20
      errors.add(:base, "Your organization has been rate-limited from creating new cards. Please try again tomorrow; for help, email hcb@hackclub.com.")
    end
  end

end
