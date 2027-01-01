# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillDonationPaymentMethodsTask do
  include DonationSupport

  before do
    stub_donation_payment_intent_creation
    allow_any_instance_of(described_class).to receive(:sleep)
  end

  def payment_intent(latest_charge)
    Stripe::PaymentIntent.construct_from(id: "pi_test", latest_charge:)
  end

  let(:card_charge) do
    {
      id: "ch_test",
      object: "charge",
      payment_method_details: {
        type: "card",
        card: { brand: "visa", last4: "4242", funding: "credit", country: "US", exp_month: 8, exp_year: 2029 }
      }
    }
  end
  let(:donation) { create(:donation, aasm_state: "deposited") }

  it "only collects paid donations without payment method details" do
    paid = %w[in_transit deposited refunded].map { |aasm_state| create(:donation, aasm_state:) }
    create(:donation, aasm_state: "pending")
    create(:donation, aasm_state: "failed")
    create(:donation, aasm_state: "deposited", payment_method_details: { type: "card" })

    expect(described_class.collection).to match_array(paid)
  end

  it "stores the payment method without touching the donation, and is then done with it" do
    donation.update_columns(updated_at: 1.year.ago)
    allow(StripeService::PaymentIntent).to receive(:retrieve).and_return(payment_intent(card_charge))

    expect { described_class.process(donation) }.not_to(change { [donation.reload.updated_at, donation.versions.count] })

    expect(StripeService::PaymentIntent).to have_received(:retrieve).once.with(id: donation.stripe_payment_intent_id, expand: ["latest_charge"])
    expect(donation.payment_method_details).to include("type" => "card", "card_last4" => "4242")
    expect(described_class.collection).to be_empty
  end

  it "logs and skips a donation whose payment intent no longer exists" do
    allow(StripeService::PaymentIntent).to receive(:retrieve)
      .and_raise(Stripe::InvalidRequestError.new("No such payment_intent", "intent", code: "resource_missing"))
    allow(Rails.logger).to receive(:warn)

    described_class.process(donation)

    expect(Rails.logger).to have_received(:warn).with(/skipped donation #{donation.id}: payment intent not found/)
    expect(described_class.collection).to contain_exactly(donation)
  end

  it "skips a donation without a payment intent or a charge" do
    allow(StripeService::PaymentIntent).to receive(:retrieve).and_return(payment_intent(nil))
    without_intent = create(:donation, aasm_state: "deposited")
    without_intent.update_columns(stripe_payment_intent_id: nil)

    described_class.process(donation)
    described_class.process(without_intent)

    expect(StripeService::PaymentIntent).to have_received(:retrieve).once
    expect(described_class.collection).to contain_exactly(donation, without_intent)
  end

  it "retries when rate limited" do
    responses = [-> { raise Stripe::RateLimitError }, -> { payment_intent(card_charge) }]
    allow(StripeService::PaymentIntent).to receive(:retrieve) { responses.shift.call }

    described_class.process(donation)

    expect(donation.reload.payment_method_details).to include("card_brand" => "visa")
  end

  it "stops the run on a lasting rate limit or any other Stripe error" do
    allow(StripeService::PaymentIntent).to receive(:retrieve).and_raise(Stripe::RateLimitError)
    expect { described_class.process(donation) }.to raise_error(Stripe::RateLimitError)
    expect(StripeService::PaymentIntent).to have_received(:retrieve).exactly(described_class::MAX_RETRIES + 1).times

    allow(StripeService::PaymentIntent).to receive(:retrieve).and_raise(Stripe::InvalidRequestError.new("Bad request", nil))
    expect { described_class.process(donation) }.to raise_error(Stripe::InvalidRequestError)
  end
end
