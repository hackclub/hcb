# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillStripeCardShippingTask do
  subject(:task) { described_class.new }

  let_it_be(:event) { create(:event) }
  let_it_be(:card) { create(:stripe_card, :with_stripe_id, :physical, event:) }

  before { allow(task).to receive(:sleep) }

  def stripe_card_object(shipping)
    Stripe::Issuing::Card.construct_from(id: card.stripe_id, status: "active", shipping:)
  end

  def stub_shipping(shipping)
    allow(Stripe::Issuing::Card).to receive(:retrieve).with(card.stripe_id).and_return(stripe_card_object(shipping))
  end

  it "only collects physical cards that aren't canceled and have no shipping status" do
    create(:stripe_card, :with_stripe_id, event:)
    create(:stripe_card, :with_stripe_id, :physical, event:, stripe_status: "canceled")
    create(:stripe_card, :with_stripe_id, :physical, event:, stripe_shipping_status: "delivered")
    create(:stripe_card, :physical, event:)

    expect(task.collection).to contain_exactly(card)
  end

  it "stores the card's shipping progress and nothing else" do
    stub_shipping(status: "shipped", eta: Time.utc(2026, 12, 21).to_i, carrier: "usps", tracking_number: "9400", name: "Someone else")

    expect { task.process(card) }.to change { card.reload.attributes }.to(
      card.attributes.merge(
        "stripe_shipping_status"          => "shipped",
        "stripe_shipping_eta"             => Time.utc(2026, 12, 21),
        "stripe_shipping_carrier"         => "usps",
        "stripe_shipping_tracking_number" => "9400"
      )
    )
    expect(task.collection).to be_empty
  end

  it "doesn't cancel a returned card or email its cardholder" do
    stub_shipping(status: "returned", eta: nil, carrier: nil, tracking_number: nil)

    expect { task.process(card) }.not_to have_enqueued_mail
    expect(card.reload).to have_attributes(stripe_shipping_status: "returned", stripe_status: "active", lost_in_shipping: false)
  end

  it "leaves a card with no shipping details on Stripe alone" do
    stub_shipping(nil)

    task.process(card)

    expect(card.reload.stripe_shipping_status).to be_nil
  end

  it "waits before each card" do
    stub_shipping(nil)

    task.process(card)

    expect(task).to have_received(:sleep).with(0.2).once
  end

  it "backs off and retries when Stripe rate limits it" do
    responses = [-> { raise Stripe::RateLimitError }, -> { stripe_card_object({ status: "delivered" }) }]
    allow(Stripe::Issuing::Card).to receive(:retrieve) { responses.shift.call }

    task.process(card)

    expect(card.reload.stripe_shipping_status).to eq("delivered")
    expect(task).to have_received(:sleep).twice
  end

  it "stops the run when Stripe keeps rate limiting it" do
    allow(Stripe::Issuing::Card).to receive(:retrieve).and_raise(Stripe::RateLimitError)

    expect { task.process(card) }.to raise_error(Stripe::RateLimitError)
    expect(card.reload.stripe_shipping_status).to be_nil
  end

  it "skips a card that no longer exists on Stripe" do
    allow(Stripe::Issuing::Card).to receive(:retrieve).and_raise(Stripe::InvalidRequestError.new("No such card", "id", code: "resource_missing"))

    expect { task.process(card) }.not_to raise_error
    expect(card.reload.stripe_shipping_status).to be_nil
  end
end
