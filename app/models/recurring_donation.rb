# frozen_string_literal: true

# == Schema Information
#
# Table name: recurring_donations
#
#  id                                  :bigint           not null, primary key
#  amount                              :integer
#  anonymous                           :boolean          default(FALSE), not null
#  canceled_at                         :datetime
#  email                               :text
#  fee_covered                         :boolean          default(FALSE), not null
#  last4_ciphertext                    :text
#  message                             :text
#  migrated_from_legacy_stripe_account :boolean          default(FALSE)
#  name                                :text
#  stripe_client_secret                :text
#  stripe_current_period_end           :datetime
#  stripe_status                       :text
#  tax_deductible                      :boolean          default(TRUE), not null
#  url_hash                            :text
#  created_at                          :datetime         not null
#  updated_at                          :datetime         not null
#  event_id                            :bigint           not null
#  stripe_customer_id                  :text
#  stripe_payment_intent_id            :text
#  stripe_subscription_id              :text
#
# Indexes
#
#  index_recurring_donations_on_email                   (email)
#  index_recurring_donations_on_event_id                (event_id)
#  index_recurring_donations_on_stripe_subscription_id  (stripe_subscription_id) UNIQUE
#  index_recurring_donations_on_url_hash                (url_hash) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (event_id => events.id)
#
class RecurringDonation < ApplicationRecord
  include Hashid::Rails
  hashid_config salt: ""

  include HasStripeDashboardUrl
  has_stripe_dashboard_url "subscriptions", :stripe_subscription_id

  has_paper_trail

  include PublicActivity::Model
  tracked only: []

  belongs_to :event
  has_many :donations

  has_encrypted :last4

  before_create :create_stripe_subscription, unless: -> { stripe_subscription_id.present? }
  before_create :assign_unique_hash

  before_update :update_amount, if: -> { amount_changed? }
  after_update :notify_amount_changed!, if: -> { amount_previously_changed? }
  after_update_commit :log_cancellation, if: :cancellation_worth_logging?

  validates :name, presence: true
  validates :email, presence: true
  validates :email, stripe_email: true, if: :email_changed?
  validates :amount, numericality: { greater_than_or_equal_to: 100, less_than_or_equal_to: 999_999_99 }
  validates_uniqueness_of :stripe_subscription_id
  validates_uniqueness_of :email,
                          scope: :event_id,
                          on: :create,
                          conditions: -> { where(stripe_status: "active") },
                          message: ->(recurring_donation, data) { "You're already donating to #{recurring_donation.event.name}." }

  normalizes :email, with: ->(email) { email.strip.downcase }

  enum :stripe_status, {
    active: "active",
    past_due: "past_due",
    unpaid: "unpaid",
    canceled: "canceled",
    incomplete: "incomplete",
    incomplete_expired: "incomplete_expired",
    trialing: "trialing" # y'know... free trials... for donations
  }

  # Statuses a subscription can only reach after its first payment went
  # through. One canceled from `incomplete` never brought in any money.
  STARTED_STATUSES = %w[active past_due unpaid trialing].freeze

  def stripe_subscription
    @stripe_subscription ||= StripeService::Subscription.retrieve(
      id: stripe_subscription_id,
      expand: ["latest_invoice.payment_intent", "default_payment_method"]
    )
  end

  def sync_with_stripe_subscription!(subscription = stripe_subscription)
    self.stripe_subscription_id = subscription.id
    self.stripe_payment_intent_id = subscription.latest_invoice&.payment_intent&.id
    self.stripe_client_secret = subscription.latest_invoice&.payment_intent&.client_secret
    self.stripe_current_period_end = Time.at(subscription.current_period_end)
    self.stripe_status = subscription.status
    self.last4 = subscription.default_payment_method&.try(:card)&.last4
    self.canceled_at = Time.at(subscription.canceled_at) if subscription.canceled_at
    self.stripe_customer_id = subscription.customer

    self
  end

  def status_badge_color
    case stripe_status
    when "active"
      "success"
    when "canceled"
      "muted"
    when "past_due"
      "warning"
    when "unpaid"
      "warning"
    when "incomplete"
      "warning"
    when "incomplete_expired"
      "warning"
    else
      "muted"
    end
  end

  def cancel!
    StripeService::Subscription.cancel(stripe_subscription_id)
    sync_with_stripe_subscription!
    save!

    RecurringDonationMailer.with(recurring_donation: self).canceled.deliver_later
  end

  def total_donated
    if donations.loaded?
      donations.records.sum(&:amount)
    else
      donations.sum(:amount)
    end
  end

  # Like `total_donated`, but only counts donations that actually went through
  # (excludes pending, failed, and refunded ones).
  def total_received
    if donations.loaded?
      donations.records.select { |donation| donation.in_transit? || donation.deposited? }.sum(&:amount)
    else
      donations.succeeded_and_not_refunded.sum(:amount)
    end
  end

  def name(show_anonymous: false)
    anonymous? && !show_anonymous ? "Anonymous" : super()
  end

  def sync_stripe_customer!
    StripeService::Customer.update(stripe_customer_id, name:, email:)
  end

  private

  def create_stripe_subscription
    if Rails.env.development?
      test_clock = StripeService::TestHelpers::TestClock.create(frozen_time: Time.now.to_i)
      customer = StripeService::Customer.create(
        email:,
        name:,
        test_clock: test_clock.id
      )
    else
      customer = StripeService::Customer.create(
        email:,
        name:,
      )
    end

    price = StripeService::Price.create(
      currency: "usd",
      unit_amount: amount,
      recurring: { interval: "month" },
      product_data: { name: "Recurring donation to #{event.name}", statement_descriptor: event.statement_descriptor }
    )

    subscription = StripeService::Subscription.create(
      customer: customer.id,
      items: [
        { price: price.id }
      ],
      payment_behavior: "default_incomplete",
      payment_settings: { save_default_payment_method: "on_subscription" },
      expand: ["latest_invoice.payment_intent", "default_payment_method"],
      metadata: { event_id: event.id }
    )

    sync_with_stripe_subscription!(subscription)
  end

  def assign_unique_hash
    self.url_hash = SecureRandom.hex(8)
  end

  def update_amount
    return if canceled?

    # Create the new price
    price = StripeService::Price.create(
      currency: "usd",
      unit_amount: amount,
      recurring: { interval: "month" },
      product: stripe_subscription.items.data.first.price.product
    )

    # Connect the subscription to the new price
    StripeService::Subscription.update(
      stripe_subscription_id,
      {
        proration_behavior: "none",
        items: [
          {
            id: stripe_subscription.items.data.first.id,
            price: price.id
          }
        ]
      }
    )
  end

  # Hooked on the status change rather than `cancel!`, since Stripe and staff
  # (from the Stripe dashboard) cancel through the webhook. Repeated webhooks
  # don't change the status, so each cancellation logs once.
  def cancellation_worth_logging?
    saved_change_to_stripe_status?(to: "canceled") && stripe_status_before_last_save.in?(STARTED_STATUSES)
  end

  def log_cancellation
    # Never fail the cancel page or the Stripe webhook over the feed.
    Rails.error.handle do
      create_activity(key: "recurring_donation.canceled", owner: nil, event_id:)
    end
  end

  def notify_amount_changed!
    RecurringDonationMailer.with(recurring_donation: self, previous_amount: amount_previously_was).amount_changed.deliver_later
  end

end
