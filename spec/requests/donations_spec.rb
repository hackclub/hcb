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

  describe "finishing a donation" do
    include DonationSupport

    before { stub_donation_payment_intent_creation }

    def paid!
      allow(StripeService::PaymentIntent).to receive(:retrieve).and_return(Stripe::PaymentIntent.construct_from(id: "pi_stub", status: "succeeded"))
    end

    def finish(donation = Donation.last)
      get finished_donation_donations_path(event, donation.url_hash)
    end

    it "shows HCB's thank-you page" do
      make_donation(email: "jane@example.com")
      paid!
      finish

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Thanks for donating!")
    end

    context "when the organization redirects its donors" do
      before { event.config.update!(donation_redirect_url: "https://example.com/thanks") }

      it "sends the donor to the organization's page with a signed token" do
        make_donation(email: "jane@example.com")
        paid!
        finish

        expect(response).to have_http_status(:found)
        expect(response.location).to start_with("https://example.com/thanks?donation_token=")
      end

      it "only redirects once: going back shows HCB's thank-you page" do
        make_donation(email: "jane@example.com")
        paid!
        finish
        finish

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Thanks for donating!")
      end

      it "shows HCB's thank-you page while the payment hasn't gone through" do
        make_donation(email: "jane@example.com")
        allow(StripeService::PaymentIntent).to receive(:retrieve).and_return(Stripe::PaymentIntent.construct_from(id: "pi_stub", status: "processing"))
        finish

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Thanks for donating!")
      end

      it "doesn't redirect anyone else who opens the link" do
        make_donation(email: "jane@example.com")
        paid!
        cookies.delete("donation_redirect")
        finish

        expect(response).to have_http_status(:ok)
      end

      it "doesn't redirect an old donation's link for the donor's next donation" do
        make_donation(email: "jane@example.com")
        earlier = Donation.last
        make_donation(email: "jane@example.com")
        paid!
        finish(earlier)

        expect(response).to have_http_status(:ok)
      end

      it "stops redirecting after an hour" do
        make_donation(email: "jane@example.com")
        paid!

        travel_to(61.minutes.from_now) { finish }

        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "GET jwks" do
    include DonationSupport

    it "publishes the key that verifies a redirect token, without signing in" do
      get "/donations/jwks"

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("public").and include("max-age=3600")
      keys = response.parsed_body.fetch("keys")
      expect(keys.sole).to include("kty" => "EC", "crv" => "P-256", "alg" => "ES256", "use" => "sig")
      expect(keys.sole).not_to include("d")

      stub_donation_payment_intent_creation
      token = Donation::RedirectToken.new(create(:donation, event:)).token
      expect { JWT.decode(token, nil, true, algorithms: ["ES256"], jwks: { keys: }) }.not_to raise_error
    end
  end

  describe "GET start_donation" do
    def donation_page
      Nokogiri::HTML5(response.body)
    end

    it "is light by default" do
      get start_donation_donations_path(event.slug)

      expect(response).to have_http_status(:ok)
      expect(donation_page.at_css("html")["data-dark"]).to eq("false")
    end

    it "shows the page in dark mode when the link asks for it" do
      get start_donation_donations_path(event.slug, dark: 1)

      expect(donation_page.at_css("html")["data-dark"]).to eq("true")
    end

    it "stays in dark mode on later pages once the link has asked for it" do
      get start_donation_donations_path(event.slug, dark: 1)
      get start_donation_donations_path(event.slug)

      expect(donation_page.at_css("html")["data-dark"]).to eq("true")
    end

    it "sets the background color from the link" do
      get start_donation_donations_path(event.slug, background: "ff0000")

      expect(donation_page.css("style").map(&:text).join).to match(/body\s*{\s*background-color: #ff0000 !important;/)
    end

    it "ignores a background that isn't a hex color" do
      get start_donation_donations_path(event.slug, background: "red")

      expect(donation_page.css("style").map(&:text).join).not_to include("background-color: #")
    end
  end
end
