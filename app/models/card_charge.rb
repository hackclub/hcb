# frozen_string_literal: true

# == Schema Information
#
# Table name: card_charges
#
#  id                                :bigint           not null, primary key
#  authorization_method              :string
#  merchant_category                 :string
#  created_at                        :datetime         not null
#  updated_at                        :datetime         not null
#  merchant_network_id               :string
#  raw_pending_stripe_transaction_id :bigint
#  stripe_card_id                    :bigint
#
# Indexes
#
#  index_card_charges_on_merchant_category                  (merchant_category)
#  index_card_charges_on_merchant_network_id                (merchant_network_id)
#  index_card_charges_on_raw_pending_stripe_transaction_id  (raw_pending_stripe_transaction_id) UNIQUE
#  index_card_charges_on_stripe_card_id                     (stripe_card_id)
#
# Foreign Keys
#
#  fk_rails_...  (raw_pending_stripe_transaction_id => raw_pending_stripe_transactions.id) ON DELETE => nullify
#  fk_rails_...  (stripe_card_id => stripe_cards.id)
#
# Raw objects are matched to their charge purely by Stripe IDs: a
# RawPendingStripeTransaction's `stripe_transaction_id` and a
# RawStripeTransaction's `stripe_authorization_id` both hold the Stripe
# authorization ID (iauth_...).
class CardCharge < ApplicationRecord
  include HasStripeDashboardUrl
  has_stripe_dashboard_url "issuing/transactions", :remote_stripe_ipi_id, as: :stripe_txn_dashboard_url
  has_stripe_dashboard_url "issuing/authorizations", :remote_stripe_iauth_id, as: :stripe_auth_dashboard_url

  belongs_to :raw_pending_stripe_transaction, optional: true
  belongs_to :stripe_card, optional: true
  has_many :card_charge_raw_stripe_transactions, dependent: :destroy
  has_many :raw_stripe_transactions, through: :card_charge_raw_stripe_transactions

  has_one :ledger_item, class_name: "Ledger::Item", as: :linked_object

  before_create :set_merchant_data
  before_create :set_stripe_card
  # On every save, not only on create, since the authorization can arrive
  # after the charge settles.
  before_save :set_authorization_method
  # An authorization that arrives late can say the charge was paid in person.
  after_update if: -> { saved_change_to_authorization_method? && card_present? && ledger_item.present? } do
    Ledger::Subscription.unlink(ledger_item)
  end

  def stripe_cardholder
    stripe_card&.stripe_cardholder
  end

  def merchant_data
    (raw_stripe_transactions.last || raw_pending_stripe_transaction)&.stripe_transaction&.dig("merchant_data")
  end

  IN_PERSON_AUTHORIZATION_METHODS = %w[chip swipe contactless].freeze

  # Not paid in person, going by the authorization. A charge without one (a
  # force capture) counts as not in person.
  scope :card_not_present, -> { where(authorization_method: nil).or(where.not(authorization_method: IN_PERSON_AUTHORIZATION_METHODS)) }

  # Paid in person (chip, swipe or tap), going by the authorization.
  def card_present?
    authorization_method.in?(IN_PERSON_AUTHORIZATION_METHODS)
  end

  # What Stripe called the merchant, for naming one YellowPages doesn't know.
  def stripe_merchant_name
    merchant_data&.dig("name")&.strip.presence&.titleize
  end

  def merchant_currency
    (raw_stripe_transactions.last || raw_pending_stripe_transaction)&.stripe_transaction&.dig("merchant_currency")
  end

  # What the merchant charged, in their own currency. Prefers the settled
  # transaction, since that's where the ledger item's amount comes from too.
  def merchant_amount
    transaction = (raw_stripe_transactions.last || raw_pending_stripe_transaction)&.stripe_transaction
    amount, currency = transaction&.values_at("merchant_amount", "merchant_currency")
    return nil if amount.nil? || currency.blank? || Money::Currency.find(currency).nil?

    Money.from_cents(amount.abs, currency.upcase)
  end

  def foreign_currency?
    amount = merchant_amount
    amount.present? && amount.currency != Money.default_currency
  end

  # Only Stripe authorizations carry verification data; settled transactions
  # don't, so a charge that settled before it was reversed must still read it
  # from the authorization.
  def verification_data
    raw_pending_stripe_transaction&.stripe_transaction&.dig("verification_data") || {}
  end

  # The checks Stripe reported as mismatched when the charge was authorized,
  # e.g. "address_postal_code_check" or "cvc_check".
  def failed_verification_checks
    verification_data.select { |check, result| check.end_with?("check") && result == "mismatch" }.keys
  end

  # What the cardholder was charged, before any refund: the captured amount once
  # the charge has settled, otherwise the amount that was authorized. Nothing
  # else can say: the ledger item's amount nets to zero once a charge is
  # reversed or released, Stripe zeroes a released authorization's amount, and
  # the pending transaction import copies that zero onto the canonical pending
  # transaction. The authorization's request history keeps the amount of every
  # request Stripe approved.
  def amount_cents
    captured_cents = raw_stripe_transactions.reject(&:refund?).sum { |transaction| transaction.amount_cents.to_i }.abs
    return captured_cents if captured_cents.positive?

    requests = raw_pending_stripe_transaction&.stripe_transaction&.dig("request_history") || []
    requests.select { |request| request["approved"] }.sum { |request| request["amount"].to_i }.abs
  end

  # What the cardholder got back: the sum of the charge's refunds. The ledger
  # item's amount can't say, since it nets the refunds against the capture.
  def refunded_amount_cents
    raw_stripe_transactions.select(&:refund?).sum { |transaction| transaction.amount_cents.to_i }.abs
  end

  def icon
    merchant = YellowPages::Merchant.lookup(network_id: merchant_network_id || "")
    categorised_category = BreakdownEngine::Categorizer.new(merchant_category).run

    if merchant.icon.present?
      merchant
    elsif %w[passenger_railways railroads commuter_transport_and_ferries].include?(merchant_category)
      "train"
    elsif categorised_category == "Food"
      "food"
    elsif categorised_category == "Apparel"
      "shirt"
    else
      "card"
    end
  end

  def stripe_merchant_data
    raw_pending_stripe_transaction&.stripe_transaction&.dig("merchant_data") || raw_stripe_transactions.first&.stripe_transaction&.[]("merchant_data")
  end

  def stripe_refund?
    raw_stripe_transactions.first&.refund? && raw_pending_stripe_transaction.nil? || (raw_stripe_transactions.size > 0 && ledger_item.amount_cents > 0)
  end

  def stripe_cash_withdrawal?
    StripeAuthorizationService::CASH_WITHDRAWAL_CATEGORY_CODES.include?(stripe_merchant_data&.[]("category_code"))
  end

  def stripe_atm_fee
    raw_pending_stripe_transaction&.stripe_transaction&.dig("amount_details")&.dig("atm_fee") || raw_stripe_transactions.first&.stripe_transaction&.dig("amount_details")&.dig("atm_fee")
  end

  def remote_stripe_ipi_id
    return nil unless raw_stripe_transactions.first

    raw_stripe_transactions.first.stripe_transaction_id
  end

  def remote_stripe_iauth_id
    return nil unless raw_pending_stripe_transaction

    raw_pending_stripe_transaction.stripe_transaction_id
  end

  # Finds the charge for a Stripe authorization ID (iauth_...), whether it was
  # first seen as an authorization or as a settled transaction.
  def self.find_by_stripe_authorization_id(stripe_authorization_id)
    return nil if stripe_authorization_id.blank?

    joins(:raw_pending_stripe_transaction).find_by(raw_pending_stripe_transactions: { stripe_transaction_id: stripe_authorization_id }) ||
      joins(:raw_stripe_transactions).find_by(raw_stripe_transactions: { stripe_authorization_id: })
  end

  def self.link_raw_pending_stripe_transaction!(raw_pending_stripe_transaction)
    if existing = raw_pending_stripe_transaction.card_charge || find_by_stripe_authorization_id(raw_pending_stripe_transaction.stripe_transaction_id)
      existing.update!(raw_pending_stripe_transaction:) if existing.raw_pending_stripe_transaction_id.nil?

      existing
    else
      charge = create!(raw_pending_stripe_transaction:)

      # set_merchant_data reads raw_stripe_transactions in a before_create hook,
      # which caches the (empty) collection on this instance. Reset it so the
      # charge picks up transactions that settle onto it later.
      charge.association(:raw_stripe_transactions).reset

      charge
    end
  end

  def self.link_raw_stripe_transaction!(raw_stripe_transaction)
    existing = raw_stripe_transaction.card_charge
    return existing if existing.present?

    charge = if charge = find_by_stripe_authorization_id(raw_stripe_transaction.stripe_authorization_id)
               charge.raw_stripe_transactions << raw_stripe_transaction unless charge.raw_stripe_transactions.include?(raw_stripe_transaction)

               charge
             else
               create!(raw_stripe_transactions: [raw_stripe_transaction])
             end

    # Reading card_charge above caches nil on the has_one :through, and
    # creating the join record from the charge's side doesn't write it back.
    raw_stripe_transaction.association(:card_charge_raw_stripe_transaction).reset
    raw_stripe_transaction.association(:card_charge).reset

    charge
  end

  def set_merchant_data
    self.merchant_network_id ||= merchant_data&.[]("network_id")
    self.merchant_category ||= merchant_data&.[]("category")
  end

  def set_authorization_method
    self.authorization_method ||= raw_pending_stripe_transaction&.stripe_transaction&.dig("authorization_method")
  end

  def set_stripe_card
    self.stripe_card_id ||= (raw_stripe_transactions.last || raw_pending_stripe_transaction)&.stripe_card&.id
  end

end
