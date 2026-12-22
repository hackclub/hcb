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

  describe "GET start_donation" do
    before { event.update!(donation_page_enabled: true) }

    it "shows the form first, then the other ways to give" do
      Flipper.enable(:ways_to_give_2026_12_16)
      allow(TurnstileService).to receive(:enabled?).and_return(false)

      get start_donation_donations_path(event)

      expect(response).to have_http_status(:ok)
      body = response.body
      expect(body).to include("Continue →")
      expect(body).to include("Other ways to give")
      expect(body.index("Continue →")).to be < body.index("Other ways to give")
    end

    it "is not found when the donation page is disabled" do
      event.update!(donation_page_enabled: false)

      get start_donation_donations_path(event)

      expect(response).to have_http_status(:not_found)
    end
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

    describe "the tax-deductibility line in the footer" do
      let(:line) { "Donations are tax-deductible to the extent allowed by law." }

      it "is on the payment and thank-you pages for a tax-deductible donation" do
        make_donation(email: "jane@example.com")
        follow_redirect!
        expect(response.body).to include(line)

        finish
        expect(response.body).to include(line)
      end

      it "is left off them when the donor is receiving goods" do
        make_donation(email: "jane@example.com", goods: "1")
        expect(Donation.last).not_to be_tax_deductible
        follow_redirect!
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("is fiscally sponsored by")
        expect(response.body).not_to include(line)

        finish
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(line)
      end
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
      expect(keys.sole).to include("kty" => "EC", "crv" => "P-384", "alg" => "ES384", "use" => "sig")
      expect(keys.sole).not_to include("d")

      stub_donation_payment_intent_creation
      token = Donation::RedirectToken.new(create(:donation, event:)).token
      expect { JWT.decode(token, nil, true, algorithms: ["ES384"], jwks: { keys: }) }.not_to raise_error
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

    describe "confirm screen for prefilled links" do
      let(:prefill) { { name: "Jane Smith", email: "jane@example.com", amount: 2000 } }

      def summary
        donation_page.at_css("div[data-donation-confirm-target='summary']")
      end

      def field(name)
        donation_page.at_css("[name='donation[#{name}]']:not([type=hidden])")
      end

      it "shows a summary instead of the inputs when everything required is prefilled" do
        get start_donation_donations_path(event.slug, confirm: 1, message: "Go team", **prefill)

        expect(response).to have_http_status(:ok)
        expect(summary.text).to include("Confirm these details are correct", "Jane Smith", "jane@example.com", "$20.00", "Go team")
        expect(donation_page.at_css("button[data-action='donation-confirm#edit'][data-donation-confirm-target='summary']").text).to eq("Edit")
        expect(donation_page.at_css("form")["data-controller"].split).to include("donation-confirm", "turnstile")
      end

      it "keeps the prefilled inputs in the form, hidden, so they're still submitted" do
        get start_donation_donations_path(event.slug, confirm: 1, message: "Go team", **prefill)

        expect(field(:name)["value"]).to eq("Jane Smith")
        expect(field(:email)["value"]).to eq("jane@example.com")
        expect(field(:amount)["value"]).to eq("20.00")
        expect(field(:message).text.strip).to eq("Go team")

        [:name, :email, :amount, :message].each do |name|
          expect(field(name).ancestors("[data-donation-confirm-target='fields'][hidden]")).not_to be_empty
        end
      end

      it "still gates Continue behind Turnstile" do
        get start_donation_donations_path(event.slug, confirm: 1, **prefill)

        submit = donation_page.at_css("input[type=submit][data-turnstile-target='submit']")
        expect(submit["disabled"]).to be_present
        expect(donation_page.at_css("[data-turnstile-target='widget']")).to be_present
      end

      it "states whether the donor is receiving goods instead of showing the checkbox" do
        get start_donation_donations_path(event.slug, confirm: 1, **prefill)

        expect(summary.text).to include("I am not receiving goods for this donation")
        expect(field(:goods)["checked"]).to be_nil
        expect(field(:goods).ancestors("[data-donation-confirm-target='fields'][hidden]")).not_to be_empty

        get start_donation_donations_path(event.slug, confirm: 1, goods: true, **prefill)

        expect(summary.text).to include("I am receiving goods for this donation")
        expect(field(:goods)["checked"]).to be_present
      end

      it "leaves out the message when there isn't one" do
        get start_donation_donations_path(event.slug, confirm: 1, **prefill)

        expect(summary.text).not_to include("Message")
      end

      it "escapes prefilled values" do
        get start_donation_donations_path(event.slug, confirm: 1, **prefill, name: "<b>Jane</b>", message: "<script>alert(1)</script>")

        expect(summary.css("b, script")).to be_empty
        expect(summary.text).to include("<b>Jane</b>", "<script>alert(1)</script>")
      end

      it "shows the monthly amount on the Monthly tab" do
        get start_donation_donations_path(event.slug, confirm: 1, monthly: true, **prefill)

        expect(summary.text).to match(/\$20\.00\s+\/ month/)
      end

      {
        "the name is missing"             => { name: nil },
        "the email is missing"            => { email: nil },
        "the email is invalid"            => { email: "jane@example" },
        "the amount is missing"           => { amount: nil },
        "the amount isn't a number"       => { amount: "lots" },
        "the amount is under the minimum" => { amount: 99 },
        "the amount is over the maximum"  => { amount: 100_000_000 },
      }.each do |description, override|
        it "shows the normal form when #{description}" do
          get start_donation_donations_path(event.slug, confirm: 1, **prefill.merge(override).compact)

          expect(response).to have_http_status(:ok)
          expect(summary).to be_nil
          expect(donation_page.at_css("[data-donation-confirm-target]")).to be_nil
          expect(donation_page.at_css("form")["data-controller"]).to eq("turnstile")
          expect(field(:name).ancestors("[hidden]")).to be_empty
        end
      end

      it "shows the normal form, still prefilled, without the parameter" do
        get start_donation_donations_path(event.slug, **prefill)

        expect(summary).to be_nil
        expect(donation_page.at_css("[data-donation-confirm-target]")).to be_nil
        expect(field(:name)["value"]).to eq("Jane Smith")
        expect(field(:name).ancestors("[hidden]")).to be_empty
      end
    end
  end
end
