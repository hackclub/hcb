# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Event::ApplicationsController", type: :request do
  describe "search indexing" do
    it "lets search engines index the start page under one URL" do
      get new_application_path(ref: "campaign")

      expect(response.headers["X-Robots-Tag"]).to be_nil
      canonical = Nokogiri::HTML(response.body).css("link[rel=canonical]").map { |link| link["href"] }
      expect(canonical).to eq([new_application_url])
    end

    it "lets search engines follow /apply" do
      get apply_path

      expect(response).to redirect_to(new_application_path)
      expect(response.headers["X-Robots-Tag"]).to be_nil
    end

    it "keeps the rest of the application flow out of search" do
      session = create(:user_session, user: create(:user, verified: true), verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

      get applications_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Robots-Tag"]).to eq("none")
    end
  end

  describe "GET /applications/new" do
    it "asks for an age before starting and keeps the referral for either sign-in path" do
      get new_application_path(ref: "arts&tech")

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      expect(page.css("h1").map { |h1| h1.text.squish }).to eq(["Your funders already work with HCB."])

      form = page.at_css("form[action='#{applications_path}']")
      choices = form.css("input[type=radio][name=teen_led][required]")
      expect(form.css("label").map { |label| label.text.strip }).to eq(["Over 18", "18 or under"])
      expect(choices.pluck("value")).to contain_exactly("true", "false")
      expect(choices.none? { |choice| choice.key?("checked") }).to be(true)
      expect(form.at_css("input[name=referral_code]")["value"]).to eq("arts&tech")

      sign_in = auth_users_path(return_to: apply_path(ref: "arts&tech"), require_reload: true, purpose: "application")
      expect(page.at_css("a[href='#{sign_in}']")).to be_present
    end

    it "shows the project prints, featured funders, both testimonials, and the trust links" do
      get new_application_path

      page = Nokogiri::HTML(response.body)
      expect(page.css(".app-begin__gallery a").pluck("href")).to eq(["https://hcb.hackclub.com/reboot", "https://hcb.hackclub.com/ai-security-forum/ledger", "https://hcb.hackclub.com/green-mountain-robotics"])
      expect(page.css(".app-begin__funders a img").pluck("alt")).to contain_exactly(
        "Coefficient Giving", "Longview Philanthropy", "Gates Foundation",
        "Ford Foundation", "BlueDot Impact", "Renaissance Philanthropy",
        "Survival and Flourishing Fund", "Future of Life Institute", "Schmidt Sciences",
        "Alfred P. Sloan Foundation", "Omidyar Network", "Founders Pledge"
      )
      expect(page.css(".app-begin__quotes summary").map { |summary| summary.text.squish }).to eq(["About Jasmine Sun", "About Richard Littauer"])
      expect(page.css(".app-begin__raised").pluck("href")).to eq(["https://hcb.hackclub.com/reboot", "https://hcb.hackclub.com/curioss"])
      expect(page.css(".app-begin__facts a").pluck("href")).to eq(["https://the.hackfoundation.org", funders_path, "https://hackclub.com/fiscal-sponsorship"])
    end
  end

  describe "draft application steps" do
    it "marks the current step and keeps a link back to My applications" do
      application = create(:event_application)
      session = create(:user_session, user: application.user, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

      {
        project_info_application_path(application)  => "Your project",
        personal_info_application_path(application) => "About you",
        review_application_path(application)        => "Review"
      }.each do |path, label|
        get path

        expect(response).to have_http_status(:ok)
        page = Nokogiri::HTML(response.body)
        expect(page.css("li[aria-current='step'] > span").map(&:text)).to eq([label])
        expect(page.css(".apply-draft__tabs li[aria-current='step'] .step-tab.active > span").map(&:text)).to eq([label])
        expect(page.at_css("header a[href='#{applications_path}']").text).to eq("My applications")
      end
    end
  end

  describe "phone number label" do
    it "points at the visible phone input on the personal info and edit pages" do
      application = create(:event_application)
      admin = create(:user, :make_admin)

      [
        [application.user, personal_info_application_path(application)],
        [admin, edit_application_path(application)]
      ].each do |user, path|
        session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
        allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

        get path

        expect(response).to have_http_status(:ok)
        page = Nokogiri::HTML(response.body)
        expect(page.at_css("label[for='phone_raw']").text.squish).to eq("Mobile phone number *")
        expect(page.at_css("input#phone_raw[type='tel']")).to be_present
      end
    end
  end

  describe "the applicant's name on cards" do
    it "is previewed and can be changed along with their name" do
      application = create(:event_application, user: create(:user, full_name: "Dead Name"))

      [application.user, create(:user, :make_admin)].each do |user|
        session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
        allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

        get user.admin? ? edit_application_path(application) : personal_info_application_path(application)

        expect(response.parsed_body.at_css("[data-card-name-target=preview]").text.squish).to eq("#{user.admin? ? "Their" : "Your"} name will appear as Dead Name on cards.")
        expect(response.parsed_body.at_css("input[name='event_application[card_name]']")).to be_present
      end

      patch application_path(application), params: { event_application: { preferred_name: "Fiona Hackworth", card_name: "Fiona H" } }

      expect(application.user.reload).to have_attributes(preferred_name: "Fiona Hackworth", card_name: "Fiona H")
    end
  end

  describe "budget labels" do
    it "points at the budget and committed amount inputs on the project info and edit pages" do
      application = create(:event_application, teen_led: false)
      admin = create(:user, :make_admin)

      [
        [application.user, project_info_application_path(application)],
        [admin, edit_application_path(application)]
      ].each do |user, path|
        session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
        allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

        get path

        expect(response).to have_http_status(:ok)
        page = Nokogiri::HTML(response.body)
        expect(page.at_css("label[for='annual_budget_field']").text.squish).to eq("Annual budget *")
        expect(page.at_css("input#annual_budget_field")).to be_present
        expect(page.at_css("label[for='committed_amount_field']").text.squish).to eq("Committed amount *")
        expect(page.at_css("input#committed_amount_field")).to be_present
      end
    end
  end

  describe "GET /applications/:id" do
    it "resumes a draft with the saved choice and returns to the same project's details" do
      application = create(:event_application, teen_led: true)
      session = create(:user_session, user: application.user, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

      get application_path(application)

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css("#application-title").text).to eq("Continue your application")
      action = application_path(application, return_to: project_info_application_path(application))
      form = page.at_css("form[action='#{action}']")
      expect(form.at_css("input[name='_method']")["value"]).to eq("patch")
      expect(form.at_css("input[name='event_application[teen_led]'][checked]")["value"]).to eq("true")
      expect(page.at_css("form[action='#{archive_application_path(application)}']")).to be_present
      expect(page.at_css("a[href='#{applications_path}']").text).to eq("My applications")
    end
  end

  describe "POST /applications" do
    context "when signed out" do
      def return_to_from_redirect
        Rack::Utils.parse_query(URI.parse(response.location).query)["return_to"]
      end

      def referral_code_in(return_to)
        Rack::Utils.parse_query(URI.parse(return_to).query)["referral_code"]
      end

      it "keeps the referral code in return_to so it's saved after signing in" do
        post applications_path, params: { teen_led: "true", referral_code: "hcb-ref-123" }

        return_to = start_applications_path(teen_led: "true", referral_code: "hcb-ref-123")
        expect(response).to redirect_to(auth_users_path(return_to:, require_reload: true, purpose: "application"))
      end

      it "round-trips a referral code containing URL-special characters" do
        post applications_path, params: { teen_led: "true", referral_code: "a&b#c?d" }

        expect(referral_code_in(return_to_from_redirect)).to eq("a&b#c?d")
      end

      it "carries the referral code through to the login form" do
        post applications_path, params: { teen_led: "true", referral_code: "hcb-ref-123" }
        follow_redirect!

        hidden_return_to = Nokogiri::HTML(response.body).at_css("input[name='login[return_to]']")["value"]
        expect(hidden_return_to).to eq(start_applications_path(teen_led: "true", referral_code: "hcb-ref-123"))
      end

      it "leaves a blank referral code out of return_to" do
        post applications_path, params: { teen_led: "true", referral_code: "" }

        expect(return_to_from_redirect).to eq(start_applications_path(teen_led: "true"))
      end

      it "caps the referral code at 100 characters" do
        post applications_path, params: { teen_led: "true", referral_code: "x" * 500 }

        expect(referral_code_in(return_to_from_redirect)).to eq("x" * 100)
      end

      it "ignores a nested referral code instead of erroring" do
        post applications_path, params: { teen_led: "true", referral_code: { nested: "value" } }

        expect(return_to_from_redirect).to eq(start_applications_path(teen_led: "true"))
      end
    end
  end

  describe "PATCH /applications/:id" do
    let_it_be(:user) { create(:user, verified: true) }
    let_it_be(:application) { create(:event_application, user:) }

    before do
      session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    end

    it "redirects to return_to when it's on this host" do
      patch application_path(application), params: { event_application: { name: "New name" }, return_to: personal_info_application_path(application) }

      expect(application.reload.name).to eq("New name")
      expect(response).to redirect_to(personal_info_application_path(application))
    end

    it "falls back to the application when return_to is missing" do
      patch application_path(application), params: { event_application: { name: "New name" } }

      expect(response).to redirect_to(application_path(application))
    end

    it "falls back to the application when return_to points off-host" do
      patch application_path(application), params: { event_application: { name: "New name" }, return_to: "https://example.com/elsewhere" }

      expect(response).to redirect_to(application_path(application))
    end

    it "responds with no content when autosaving" do
      patch application_path(application), params: { event_application: { name: "New name" }, autosave: "true" }

      expect(application.reload.name).to eq("New name")
      expect(response).to have_http_status(:no_content)
    end
  end

  describe "GET /applications/start" do
    # The URL a visitor lands on after signing in, via the login's return_to.
    context "when signed in" do
      let_it_be(:user) { create(:user, verified: true) }

      before do
        session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
        allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
      end

      it "saves the referral code from the query string" do
        get start_applications_path(teen_led: "true", referral_code: "hcb-ref-123")

        application = user.applications.sole
        expect(application.referral_code).to eq("hcb-ref-123")
        expect(application.teen_led).to be(true)
        expect(response).to redirect_to(project_info_application_path(application))
      end

      it "stores a blank referral code as nil" do
        get start_applications_path(teen_led: "true", referral_code: "")

        expect(user.applications.sole.referral_code).to be_nil
      end
    end
  end
end
