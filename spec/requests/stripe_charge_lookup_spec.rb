# frozen_string_literal: true

require "rails_helper"

RSpec.describe "GET /stripe_charge_lookup", type: :request do
  let(:user) { create(:user, :make_auditor) }

  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer)

    user_session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)

    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(user_session)
  end

  def create_donation(**attributes)
    allow_any_instance_of(Donation).to receive(:create_stripe_payment_intent)
    create(:donation, **attributes)
  end

  def lookup = get("/stripe_charge_lookup", params: { id: "ch_123" })

  context "when signed in as a regular user" do
    let(:user) { create(:user) }

    it "denies access without calling Stripe" do
      expect(StripeService::Charge).not_to receive(:retrieve)

      lookup

      expect(response).to redirect_to(root_path)
    end

    it "doesn't reveal the organization behind an invoice's charge" do
      invoice = create(:invoice, stripe_charge_id: "ch_123")

      lookup

      expect(response).to redirect_to(root_path)
      expect(response.body).not_to include(invoice.event.name)
    end
  end

  it "finds an invoice by its charge" do
    invoice = create(:invoice, stripe_charge_id: "ch_123")

    lookup

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(
      "event_id" => invoice.event.id, "event_name" => invoice.event.name, "payment_type" => "Invoice", "payment_id" => invoice.id
    )
  end

  it "finds a donation by its charge's payment intent" do
    donation = create_donation(stripe_payment_intent_id: "pi_123")
    allow(StripeService::Charge).to receive(:retrieve).with("ch_123").and_return({ "payment_intent" => "pi_123" })

    lookup

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("event_id" => donation.event.id, "payment_type" => "Donation", "payment_id" => donation.id)
  end

  it "returns 404 when the charge isn't for an invoice or donation" do
    allow(StripeService::Charge).to receive(:retrieve).and_return({ "payment_intent" => "pi_other" })

    lookup

    expect(response).to have_http_status(:not_found)
  end

  it "returns 404 when the charge has no payment intent, even if a donation has none either" do
    create_donation(stripe_payment_intent_id: nil)
    allow(StripeService::Charge).to receive(:retrieve).and_return({ "payment_intent" => nil })

    lookup

    expect(response).to have_http_status(:not_found)
  end

  it "returns 404 when Stripe doesn't know the charge" do
    allow(StripeService::Charge).to receive(:retrieve).and_raise(StripeService::InvalidRequestError.new("No such charge: 'ch_123'", "id"))

    lookup

    expect(response).to have_http_status(:not_found)
  end
end
