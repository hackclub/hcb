# frozen_string_literal: true

require "rails_helper"

RSpec.describe Donation::RedirectToken do
  include DonationSupport

  let(:event) { create(:event) }

  before do
    event.config.update!(donation_redirect_url: "https://example.com/thanks?from=hcb")
  end

  def remote_payment_intent(status)
    allow(StripeService::PaymentIntent).to receive(:retrieve).and_return(Stripe::PaymentIntent.construct_from(id: "pi_stub", status:))
  end

  def token_in(url)
    URI.decode_www_form(URI.parse(url).query).to_h.fetch("donation_token")
  end

  # Verified the way an organization's site would: with the published keys alone
  def verified_claims(url)
    JWT.decode(token_in(url), nil, true, algorithms: ["ES256"], jwks: described_class.jwks, aud: event.public_id, verify_aud: true).first
  end

  describe "for a one-time donation" do
    before { stub_donation_payment_intent_creation }

    # The stubbed payment is for $12.34
    let(:donation) do
      create(:donation, event:, name: "Jane Smith", fee_covered: true, tax_deductible: false, anonymous: true, utm_source: "newsletter", utm_campaign: "spring")
    end

    it "sends a paid donation to the organization's page with a token its site can verify" do
      donation.update!(aasm_state: "in_transit")

      url = described_class.new(donation).redirect_url

      expect(url).to start_with("https://example.com/thanks?from=hcb&donation_token=")
      expect(verified_claims(url)).to include(
        "aud"                => event.public_id,
        "jti"                => donation.public_id,
        "organization_id"    => event.public_id,
        "donation_id"        => donation.public_id,
        "transaction_id"     => donation.local_hcb_code.public_id,
        "recurring_donor_id" => nil,
        "amount_cents"       => 12_34,
        "monthly"            => false,
        "goods"              => true,
        "fee_covered"        => true,
        "name"               => "Jane Smith",
        "anonymous"          => true,
        "utm_source"         => "newsletter",
        "utm_medium"         => nil,
        "utm_campaign"       => "spring"
      )
    end

    it "expires" do
      donation.update!(aasm_state: "in_transit")

      claims = verified_claims(described_class.new(donation).redirect_url)

      expect(claims["exp"] - claims["iat"]).to eq(1.hour.to_i)
    end

    it "asks Stripe when our record hasn't caught up with the payment yet" do
      remote_payment_intent("succeeded")

      expect(described_class.new(donation).redirect_url).to be_present
    end

    it "doesn't sign a donation that hasn't been paid" do
      remote_payment_intent("requires_payment_method")

      expect(described_class.new(donation).redirect_url).to be_nil
    end

    it "doesn't sign a refunded or failed donation" do
      %w[refunded failed].each do |state|
        donation.update!(aasm_state: state)

        expect(described_class.new(donation).redirect_url).to be_nil
      end
    end

    it "keeps donors on HCB's page when Stripe can't be reached" do
      allow(StripeService::PaymentIntent).to receive(:retrieve).and_raise(Stripe::APIConnectionError)

      expect(described_class.new(donation).redirect_url).to be_nil
    end

    it "does nothing for an organization without a redirect" do
      donation.update!(aasm_state: "in_transit")
      event.config.update!(donation_redirect_url: nil)

      expect(described_class.new(donation).redirect_url).to be_nil
    end

    it "does nothing in production until a signing key is set" do
      donation.update!(aasm_state: "in_transit")
      described_class.reset!
      allow(Rails.env).to receive(:production?).and_return(true)

      expect(described_class.new(donation).redirect_url).to be_nil
      expect(described_class.jwks).to eq({ keys: [] })
    ensure
      described_class.reset!
    end

    it "signs with the configured key" do
      donation.update!(aasm_state: "in_transit")
      key = OpenSSL::PKey::EC.generate("prime256v1")
      described_class.reset!
      # Stored on one line, as secrets managers do
      allow(Credentials).to receive(:fetch).and_call_original
      allow(Credentials).to receive(:fetch).with(:DONATION_REDIRECT_SIGNING_KEY).and_return(key.to_pem.gsub("\n", '\n'))

      token = token_in(described_class.new(donation).redirect_url)

      expect { JWT.decode(token, key, true, algorithm: "ES256") }.not_to raise_error
    ensure
      described_class.reset!
    end
  end

  describe "for a monthly donation" do
    let(:recurring_donation) do
      RecurringDonation.create!(
        event:,
        name: "Jane Smith",
        email: "jane@example.com",
        amount: 10_00,
        stripe_subscription_id: "sub_test",
        stripe_current_period_end: 1.month.from_now,
        stripe_customer_id: "cus_test",
        stripe_status: "active",
        stripe_client_secret: "pi_test_secret_abc",
        last4: "1111"
      )
    end

    it "signs it without a transaction, which doesn't exist yet" do
      url = described_class.new(recurring_donation, client_secret: "pi_test_secret_abc").redirect_url

      expect(verified_claims(url)).to include(
        "jti"                => "recurring_donor_#{recurring_donation.hashid}",
        "donation_id"        => nil,
        "transaction_id"     => nil,
        "recurring_donor_id" => recurring_donation.hashid,
        "amount_cents"       => 10_00,
        "monthly"            => true,
        "goods"              => false,
        "fee_covered"        => false,
        "name"               => "Jane Smith",
        "utm_source"         => nil
      )
    end

    it "only signs for the browser Stripe sent back from paying" do
      expect(described_class.new(recurring_donation).redirect_url).to be_nil
      expect(described_class.new(recurring_donation, client_secret: "pi_other_secret").redirect_url).to be_nil
    end

    it "doesn't sign one whose first payment hasn't gone through" do
      recurring_donation.update!(stripe_status: "incomplete")
      allow(StripeService::Subscription).to receive(:retrieve).and_return(Stripe::Subscription.construct_from(id: "sub_test", status: "incomplete"))

      expect(described_class.new(recurring_donation, client_secret: "pi_test_secret_abc").redirect_url).to be_nil
    end
  end
end
