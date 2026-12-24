# frozen_string_literal: true

require "rails_helper"

RSpec.describe Donation::RedirectToken do
  include DonationSupport

  let_it_be(:event) { create(:event) }

  before do
    event.config.update!(donation_redirect_url: "https://example.com/thanks?from=hcb")
  end

  def remote_payment_intent(status)
    allow(StripeService::PaymentIntent).to receive(:retrieve).and_return(Stripe::PaymentIntent.construct_from(id: "pi_stub", status:))
  end

  def configure_signing_key(pem)
    allow(Credentials).to receive(:fetch).and_call_original
    allow(Credentials).to receive(:fetch).with(:DONATION_REDIRECT_SIGNING_KEY).and_return(pem)
  end

  def token_in(url)
    URI.decode_www_form(URI.parse(url).query).to_h.fetch("donation_token")
  end

  # Verified the way an organization's site would: with the published keys alone
  def verified(url)
    JWT.decode(
      token_in(url), nil, true,
      algorithms: ["ES384"], jwks: described_class.jwks,
      aud: event.public_id, verify_aud: true,
      iss: "https://hcb.hackclub.com", verify_iss: true
    )
  end

  def verified_claims(url) = verified(url).first

  describe "for a one-time donation" do
    before { stub_donation_payment_intent_creation }

    # The stubbed payment is for $12.34
    let(:donation) do
      create(:donation, event:, name: "Jane Smith", fee_covered: true, tax_deductible: false, utm_source: "newsletter", utm_campaign: "spring")
    end

    it "sends a paid donation to the organization's page with a token its site can verify" do
      donation.update!(aasm_state: "in_transit")

      url = described_class.new(donation).redirect_url

      expect(url).to start_with("https://example.com/thanks?from=hcb&donation_token=")
      expect(verified_claims(url)).to include(
        "iss"                => "https://hcb.hackclub.com",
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
        "anonymous"          => false,
        "utm_source"         => "newsletter",
        "utm_medium"         => nil,
        "utm_campaign"       => "spring"
      )
    end

    it "labels itself as a JWT signed with the published key" do
      donation.update!(aasm_state: "in_transit")

      header = verified(described_class.new(donation).redirect_url).last

      expect(header).to include("typ" => "JWT", "alg" => "ES384", "kid" => described_class.jwks[:keys].sole[:kid])
    end

    it "leaves out the name of a donor who asked not to be named" do
      donation.update!(aasm_state: "in_transit", anonymous: true)

      expect(verified_claims(described_class.new(donation).redirect_url)).to include("name" => nil, "anonymous" => true)
    end

    it "expires" do
      donation.update!(aasm_state: "in_transit")

      claims = verified_claims(described_class.new(donation).redirect_url)

      expect(claims["exp"] - claims["iat"]).to eq(1.hour.to_i)
    end

    it "keeps the page's own fragment and replaces a token already in the link" do
      donation.update!(aasm_state: "in_transit")
      event.config.update!(donation_redirect_url: "https://example.com/thanks?donation_token=stale&from=hcb#top")

      url = described_class.new(donation).redirect_url

      expect(url).to start_with("https://example.com/thanks?from=hcb&donation_token=")
      expect(url).to end_with("#top")
      expect(url.scan("donation_token=").size).to eq(1)
      expect(verified_claims(url)).to include("donation_id" => donation.public_id)
    end

    it "asks Stripe when our record hasn't caught up with the payment yet" do
      remote_payment_intent("succeeded")

      expect(described_class.new(donation).redirect_url).to be_present
    end

    it "doesn't sign a donation that hasn't been paid" do
      %w[requires_payment_method processing].each do |status|
        remote_payment_intent(status)

        expect(described_class.new(donation).redirect_url).to be_nil
      end
    end

    it "doesn't sign a refunded or failed donation" do
      %w[refunded failed].each do |state|
        donation.update!(aasm_state: state)

        expect(described_class.new(donation).redirect_url).to be_nil
      end
    end

    it "still signs when Stripe's webhook records the transaction at the same moment" do
      donation.update!(aasm_state: "in_transit")
      transaction = donation.local_hcb_code
      allow(donation).to receive(:local_hcb_code).and_raise(ActiveRecord::RecordNotUnique)

      expect(verified_claims(described_class.new(donation).redirect_url)).to include("transaction_id" => transaction.public_id)
    end

    it "does nothing for an organization without a redirect" do
      donation.update!(aasm_state: "in_transit")
      event.config.update!(donation_redirect_url: nil)

      expect(described_class.new(donation).redirect_url).to be_nil
    end

    context "when something goes wrong" do
      before do
        donation.update!(aasm_state: "in_transit")
        allow(Rails.error).to receive(:report)
      end

      it "keeps donors on HCB's page when Stripe can't be reached" do
        donation.update!(aasm_state: "pending")
        allow(StripeService::PaymentIntent).to receive(:retrieve).and_raise(Stripe::APIConnectionError)

        expect(described_class.new(donation).redirect_url).to be_nil
        expect(Rails.error).to have_received(:report).with(an_instance_of(Stripe::APIConnectionError))
      end

      it "keeps donors on HCB's page when the stored link can't be parsed" do
        event.config.update_column(:donation_redirect_url, "https://exa mple.com/thanks")

        expect(described_class.new(donation).redirect_url).to be_nil
      end

      it "keeps donors on HCB's page, and publishes no key, when the signing key is unreadable" do
        configure_signing_key("not a key")

        expect(described_class.new(donation).redirect_url).to be_nil
        expect(described_class.jwks).to eq({ keys: [] })
        expect(described_class).not_to be_configured
      end
    end

    it "refuses a key on the wrong curve" do
      donation.update!(aasm_state: "in_transit")
      allow(Rails.error).to receive(:report)
      configure_signing_key(OpenSSL::PKey::EC.generate("prime256v1").to_pem)

      expect(described_class.new(donation).redirect_url).to be_nil
      expect(described_class.jwks).to eq({ keys: [] })
      expect(Rails.error).to have_received(:report).with(an_instance_of(ArgumentError)).at_least(:once)
    end

    it "does nothing outside development and test until a signing key is set" do
      donation.update!(aasm_state: "in_transit")
      allow(Rails.env).to receive(:local?).and_return(false)

      expect(described_class.new(donation).redirect_url).to be_nil
      expect(described_class.jwks).to eq({ keys: [] })
    end

    it "signs with the configured key" do
      donation.update!(aasm_state: "in_transit")
      key = OpenSSL::PKey::EC.generate("secp384r1")
      # Stored on one line, as secrets managers do
      configure_signing_key(key.to_pem.gsub("\n", '\n'))

      token = token_in(described_class.new(donation).redirect_url)

      expect { JWT.decode(token, key, true, algorithm: "ES384") }.not_to raise_error
    end
  end

  describe "the published keys" do
    it "are the same from one call to the next" do
      expect(described_class.jwks).to eq(described_class.jwks)
    end

    it "say what they're for, and hold nothing private" do
      expect(described_class.jwks[:keys].sole).to include(kty: "EC", crv: "P-384", alg: "ES384", use: "sig")
      expect(described_class.jwks[:keys].sole).not_to include(:d)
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
        stripe_payment_intent_id: "pi_test",
        stripe_current_period_end: 1.month.from_now,
        stripe_customer_id: "cus_test",
        stripe_status: "active",
        last4: "1111"
      )
    end

    it "signs it without a transaction, which doesn't exist yet" do
      url = described_class.new(recurring_donation).redirect_url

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

    context "when Stripe hasn't marked the subscription active yet" do
      before { recurring_donation.update!(stripe_status: "incomplete") }

      it "signs once the first payment has succeeded" do
        remote_payment_intent("succeeded")

        expect(described_class.new(recurring_donation).redirect_url).to be_present
      end

      it "doesn't sign while the first payment is outstanding" do
        remote_payment_intent("requires_payment_method")

        expect(described_class.new(recurring_donation).redirect_url).to be_nil
      end
    end
  end
end
