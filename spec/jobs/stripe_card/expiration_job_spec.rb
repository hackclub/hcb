# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCard::ExpirationJob do
  let(:last_month) { Date.current.prev_month }

  def expired_card(**attrs)
    create(:stripe_card, :with_stripe_id, initially_activated: true, stripe_exp_month: last_month.month, stripe_exp_year: last_month.year, **attrs)
  end

  before do
    allow(StripeService::Issuing::Card).to receive(:update)
    allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) { |card| card.stripe_status = "canceled" }
  end

  it "cancels expired cards" do
    card = expired_card

    described_class.perform_now

    expect(card.reload).to be_canceled
  end

  it "leaves card grant cards alone" do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
    card = expired_card
    create(:card_grant, stripe_card: card, event: card.event)

    described_class.perform_now

    expect(card.reload).not_to be_canceled
    expect(StripeService::Issuing::Card).not_to have_received(:update)
  end

  it "leaves frozen cards alone" do
    card = expired_card(stripe_status: "inactive")

    described_class.perform_now

    expect(card.reload).to be_frozen
    expect(StripeService::Issuing::Card).not_to have_received(:update)
  end
end
