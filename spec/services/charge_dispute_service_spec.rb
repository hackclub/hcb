# frozen_string_literal: true

require "rails_helper"

RSpec.describe ChargeDisputeService do
  include DonationSupport

  let(:donation) do
    stub_donation_payment_intent_creation
    create(:donation, amount: 50_00)
  end
  let(:status) { "needs_response" }
  let(:dispute) do
    {
      id: "dp_123",
      amount: 50_00,
      currency: "usd",
      status:,
      payment_intent: donation.stripe_payment_intent_id,
      charge: "ch_disputed",
      balance_transactions: [{ fee: 15_00 }]
    }
  end

  def service = described_class.new(dispute:)

  before do
    allow(StripeService::Topup).to receive(:create) { Stripe::StripeObject.construct_from(id: "tu_#{SecureRandom.hex(4)}") }
    allow(StripeService::Payout).to receive(:create)
  end

  describe "#withdraw" do
    it "tops up Stripe with the disputed amount once, however many times the event arrives" do
      2.times { service.withdraw }

      topup = StripeTopup.sole
      expect(topup.amount_cents).to eq(50_00)
      expect(topup.stripe_id).to be_present
      expect(topup.metadata).to include("stripe_dispute_id" => "dp_123", "purpose" => "withdrawal")
      expect(StripeService::Topup).to have_received(:create).once
      expect(donation.reload.stripe_dispute_status).to eq("needs_response")
    end

    it "retries a top-up whose Stripe call failed, under the same idempotency key" do
      calls = 0
      allow(StripeService::Topup).to receive(:create) do
        calls += 1
        raise Stripe::APIError, "Stripe is down" if calls == 1

        Stripe::StripeObject.construct_from(id: "tu_retried")
      end

      expect { service.withdraw }.to raise_error(Stripe::APIError)
      expect(StripeTopup.sole.stripe_id).to be_nil

      service.withdraw

      expect(StripeTopup.sole.stripe_id).to eq("tu_retried")
      expect(StripeService::Topup).to have_received(:create)
        .with(anything, { idempotency_key: "stripe-topup-#{StripeTopup.sole.id}" }).twice
    end

    it "asks ops to handle a dispute on an unknown payment" do
      dispute[:payment_intent] = "pi_unknown"
      allow(Rails.error).to receive(:unexpected)

      expect { service.withdraw }.to have_enqueued_mail(AdminMailer, :charge_dispute_needs_attention)
      expect(StripeTopup.count).to eq(0)
    end

    it "asks ops to handle a dispute that isn't in USD" do
      dispute[:currency] = "eur"

      expect { service.withdraw }.to have_enqueued_mail(AdminMailer, :charge_dispute_needs_attention)
      expect(StripeTopup.count).to eq(0)
    end
  end

  describe "#reinstate" do
    let(:status) { "won" }

    it "pays nothing back when nothing was withdrawn here" do
      service.reinstate

      expect(StripeService::Payout).not_to have_received(:create)
    end

    it "pays the disputed amount back out on a win" do
      service.withdraw
      service.reinstate

      expect(StripeService::Payout).to have_received(:create)
        .with(hash_including(amount: 50_00), { idempotency_key: "charge-dispute-reinstated-dp_123" }).once
    end

    it "sends a withdrawal that never reached Stripe before paying it back" do
      allow(StripeService::Topup).to receive(:create).and_raise(Stripe::APIError)
      expect { service.withdraw }.to raise_error(Stripe::APIError)

      expect { service.reinstate }.to raise_error(Stripe::APIError)
      expect(StripeService::Payout).not_to have_received(:create)
    end
  end

  describe "#charge_fee_if_lost" do
    let(:status) { "lost" }

    it "tops up Stripe with the dispute fee once" do
      service.withdraw
      2.times { service.charge_fee_if_lost }

      fee = StripeTopup.where("metadata @> ?", { purpose: "fee" }.to_json).sole
      expect(fee.amount_cents).to eq(15_00)
      expect(fee.stripe_id).to be_present
      expect(donation.reload).to be_dispute_lost
    end

    it "charges no fee when nothing was withdrawn here" do
      service.charge_fee_if_lost

      expect(StripeTopup.count).to eq(0)
    end
  end
end
