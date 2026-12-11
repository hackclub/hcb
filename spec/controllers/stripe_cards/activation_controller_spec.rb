# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCards::ActivationController do
  include SessionSupport

  around do |example|
    PublicActivity.with_tracking { example.run }
  end

  it "doesn't log turning on a new physical card as an unfreeze" do
    user = create(:user)
    event = create(:event)
    create(:organizer_position, user:, event:)
    card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user:), stripe_status: "inactive", initially_activated: false)
    allow(StripeService::Issuing::Card).to receive(:update)
    allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
      c.stripe_status = "active"
      c
    end
    create_session(user, verified: true)

    post(:create, params: { last4: card.last4 })

    expect(card.reload).to be_active
    expect(PublicActivity::Activity.where(trackable: card)).to be_empty
  end

  it "credits the cardholder with cancelling the card a new one replaces" do
    user = create(:user)
    event = create(:event)
    create(:organizer_position, user:, event:)
    cardholder = create(:stripe_cardholder, user:)
    old_card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: cardholder, initially_activated: true, last4: "1111")
    card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: cardholder, stripe_status: "inactive", initially_activated: false, replacement_for: old_card, replacement_reason: "damaged", last4: "2222")
    allow(StripeService::Issuing::Card).to receive(:update)
    allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
      c.stripe_status = c.id == old_card.id ? "canceled" : "active"
      c
    end
    create_session(user, verified: true)

    post(:create, params: { last4: card.last4 })

    expect(PublicActivity::Activity.where(trackable: old_card).sole).to have_attributes(key: "stripe_card.cancelled", owner: user)
  end
end
