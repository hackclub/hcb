# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Donations", type: :request do
  let(:event) { create(:event) }

  before do
    allow(TurnstileService).to receive_messages(site_key: "0x0000site", secret_key: "0x0000secret")
    stub_request(:post, TurnstileService::Verify::SITEVERIFY_URL).to_return(
      status: 200,
      body: { "success" => true, "action" => TurnstileService::DONATION_ACTION, "hostname" => "www.example.com" }.to_json,
      headers: { "Content-Type" => "application/json" }
    )
  end

  def make_donation(donation)
    post make_donation_donations_path(event.slug), params: {
      "cf-turnstile-response" => "0.turnstile-token",
      donation: { name: "Jane Smith", amount: "12.34" }.merge(donation)
    }
  end

  describe "POST make_donation" do
    it "rejects an email Stripe would refuse before reaching Stripe" do
      expect(StripeService::Customer).not_to receive(:create)

      expect { make_donation(email: '"jane smith"@example.com') }.not_to change(Donation, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("does not appear to be a valid email address")
    end

    it "rejects a missing email instead of crashing" do
      expect(StripeService::Customer).not_to receive(:create)

      expect { make_donation({}) }.not_to change(Donation, :count)

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "GET finished" do
    include DonationSupport

    let(:donation) do
      stub_donation_payment_intent_creation
      create(:donation, event:, aasm_state: "in_transit")
    end

    it "shows HCB's thank-you page" do
      get finished_donation_donations_path(event, donation.url_hash)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Thanks for donating!")
    end

    context "when the organization redirects its donors" do
      before { event.config.update!(donation_redirect_url: "https://example.com/thanks") }

      it "sends the donor to the organization's page with a signed token" do
        get finished_donation_donations_path(event, donation.url_hash)

        expect(response).to have_http_status(:found)
        expect(response.location).to start_with("https://example.com/thanks?donation_token=")
      end

      it "shows HCB's thank-you page when the donation wasn't paid" do
        donation.update!(aasm_state: "failed")

        get finished_donation_donations_path(event, donation.url_hash)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Thanks for donating!")
      end
    end
  end

  describe "GET jwks" do
    it "publishes the key that verifies a redirect token, without signing in" do
      get "/donations/jwks"

      expect(response).to have_http_status(:ok)
      keys = response.parsed_body.fetch("keys")
      expect(keys.sole).to include("kty" => "EC", "crv" => "P-256")
      expect(keys.sole).not_to include("d")

      token = Donation::RedirectToken.new(donation_for_token).token
      expect { JWT.decode(token, nil, true, algorithms: ["ES256"], jwks: { keys: }) }.not_to raise_error
    end

    def donation_for_token
      extend DonationSupport
      stub_donation_payment_intent_creation
      create(:donation, event:)
    end
  end
end
