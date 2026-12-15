# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::Event::SpendingByUser do
  let(:event) { create(:event) }
  let(:user) { create(:user) }
  let(:june) { Time.zone.local(Metric.year, 6, 1) }

  # A canonical transaction on this event's ledger, with the HCB code the
  # metric matches on.
  def ledger_entry(amount_cents:, hcb_code: nil, source: nil)
    create(:canonical_transaction, amount_cents:, date: june, transaction_source: source).tap do |ct|
      # A card transaction maps itself to its card's event when it's created.
      ct.reload.canonical_event_mapping || create(:canonical_event_mapping, canonical_transaction: ct, event:)
      ct.update_columns(hcb_code:) if hcb_code # mapping recomputes it, so set it last
    end
  end

  def card_purchase(amount_cents)
    cardholder = StripeCardholder.find_by(user:) || create(:stripe_cardholder, user:)
    stripe_card = create(:stripe_card, :with_stripe_id, stripe_cardholder: cardholder, event:)
    raw = create(:raw_stripe_transaction, stripe_card:, amount_cents: -amount_cents, date_posted: june)
    raw.update_columns(stripe_transaction: raw.stripe_transaction.merge("cardholder" => cardholder.stripe_id))
    ledger_entry(amount_cents: -amount_cents, source: raw)
  end

  it "adds up card purchases and ACH transfers as positive cents" do
    ledger_entry(amount_cents: 100_000) # a deposit, so the event can afford the transfer
    card_purchase(1_500)
    ach = create(:ach_transfer, event:, creator: user, amount: 20_000)
    ach.update_columns(created_at: june)
    ledger_entry(amount_cents: -20_000, hcb_code: "HCB-300-#{ach.id}")

    expect(described_class.new(subject: event).calculate).to eq(user.id => 21_500.0)
  end

  # Moving money to another HCB organization isn't spending it.
  it "leaves out transfers to other organizations" do
    card_purchase(1_500)
    disbursement = create(:disbursement, source_event: event, requested_by: user, amount: 2_824_100)
    disbursement.update_columns(created_at: june)
    ledger_entry(amount_cents: -2_824_100, hcb_code: "HCB-500-#{disbursement.id}")

    expect(described_class.new(subject: event).calculate).to eq(user.id => 1_500.0)
  end
end
