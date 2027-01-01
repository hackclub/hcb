# frozen_string_literal: true

FactoryBot.define do
  # Passing an invoice skips PersonalTransaction#send_invoice, which would
  # create one through Stripe.
  factory :personal_transaction do
    transient do
      cardholder { association(:user) }
    end

    # A real card authorization, so the ledger item's amount, linked charge and
    # author (the cardholder) are the ones it works out for itself.
    ledger_item do
      stripe_card = association(:stripe_card, :with_stripe_id, stripe_cardholder: association(:stripe_cardholder, user: cardholder))
      raw_pending_stripe_transaction = association(:raw_pending_stripe_transaction, stripe_card:)
      association(:canonical_pending_transaction, amount_cents: -50_00, event: stripe_card.event, raw_pending_stripe_transaction:).reload.ledger_item
    end
    invoice
    association :reporter, factory: :user
  end
end
