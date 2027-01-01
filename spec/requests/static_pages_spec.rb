# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Static pages", type: :request do
  describe "GET /" do
    include WebAuthnSupport

    def sign_in_from_home(user)
      get root_path
      get css_select(".hcb-sub-signin").sole["href"]
      assert_select "h1", text: "Sign in to HCB"
      assert_select "input[name=remember_me]"
      form = Nokogiri::HTML(response.body).at_css("form[action='#{logins_path}']")
      fields = form.css("input[type=hidden][name^='login[']").to_h { |field| [field["name"], field["value"]] }
      post form["action"], params: Rack::Utils.parse_nested_query(fields.to_query).merge(email: user.email)
      user.logins.last
    end

    it "offers fiscal sponsorship and sign-in without redirecting logged-out visitors" do
      get root_path

      expect(response).to have_http_status(:ok)
      assert_select "title", text: "HCB – Fiscal sponsorship by Hack Club"
      assert_select ".hcb-sub-brand[href=?] .hcb-sub-word", root_path, text: "HCB"
      assert_select "h1", text: /Raise more through\s+fiscal sponsorship/
      assert_select "a[href=?]", new_application_path
      assert_select ".hcb-hero form", count: 0
      assert_select ".hcb-welcome", count: 0
      assert_select ".hcb-sub-signin[href=?]:not([data-modal])", auth_users_path, text: "Sign in"
      assert_select "form[action=?]", logins_path, count: 0
      assert_select "#hc-proof-title", text: "These funders work with HCB."
      assert_select "body > footer" do
        assert_select "a[href=?]", docs_api_index_path, text: "API docs"
        assert_select "p", text: /HCB Visa® Commercial cards are powered by Stripe and issued by Celtic Bank\./
        assert_select "p", text: /Column N\.A\., Member FDIC/
        assert_select "p", text: /The Hack Foundation.*501\(c\)\(3\).*81-2908499/
      end
    end

    # Browsers CORS-check fonts and CSS masks, and the asset host sends no CORS headers.
    # Sprockets rewrites url(...) in compiled CSS to the asset host, so the font and mask
    # URLs stay inline in the layout and the sheets that read them load from the page origin.
    it "keeps CORS-checked font and mask URLs on the page's origin when there is an asset host" do
      asset_host = ActionController::Base.asset_host
      ActionController::Base.asset_host = "https://assets.example.com"

      get root_path

      hrefs = css_select("link[rel=stylesheet]").map { |link| link["href"] }
      expect(hrefs).to include(start_with("https://assets.example.com/assets/application"))
      origin_hrefs = hrefs.grep(/marketing|home/)
      expect(origin_hrefs).to contain_exactly(
        start_with("#{request.base_url}/assets/marketing"),
        start_with("#{request.base_url}/assets/home")
      )

      inline_css = css_select("head style").map(&:text).join("\n")
      expect(inline_css).to include(
        "url('/hcb-home/zarathustra-kerned.ttf')",
        "--engraving: url('/brand/ai-safety-engraving.svg')",
        "--hero-grid: url('/hcb-home/hero-grid.svg')"
      )
      expect(inline_css).not_to include("assets.example.com")

      compiled_css = origin_hrefs.map do |href|
        get URI.parse(href).path
        expect(response).to have_http_status(:ok)
        response.body
      end.join("\n")
      expect(compiled_css).not_to include("zarathustra-kerned.ttf", "ai-safety-engraving.svg", "hero-grid.svg")
      expect(compiled_css).to include("var(--engraving)", "var(--hero-grid)")
    ensure
      ActionController::Base.asset_host = asset_host
    end

    it "shows year-one costs and remaining funds before the calculator connects" do
      get root_path

      assert_select "#fees h3", text: "Year-one cost"
      assert_select "#fees button[aria-pressed=true]", text: "$100k"
      assert_select "#fees [data-plan=hcb] [data-cost]", text: "$7,000"
      assert_select "#fees [data-plan=sponsor] [data-cost]", text: "$8,000 – $15,000"
      assert_select "#fees [data-plan=nonprofit] [data-cost]", text: "$10,600 – $15,600"
      assert_select "#fees [data-plan=nonprofit] [data-kept]", text: "$84,400 – $89,400"
      assert_select "#comparison button", text: "About 6 months (IRS)"
      assert_select "#comparison button", text: "$1k–$6k est."
      assert_select "#comparison button", text: "Varies by size"
    end

    it "shows the same fee explanations in the calculator and comparison" do
      get root_path

      %w[hcb sponsor setup overhead].each do |fee|
        explanation = css_select("#tip-#{fee}").sole.text.squish
        assert_select "#comparison button[aria-describedby=?]", "tip-comparison-#{fee}"
        expect(css_select("#tip-comparison-#{fee}").sole.text.squish).to eq(explanation)
      end
      assert_select "#tip-comparison-sponsor a[href]", count: 2
    end

    it "does not call a first-time visitor returning after a referral click" do
      creator = create(:user, verified: true)
      program = Referral::Program.create!(name: "Referral test program", creator:)
      link = program.links.create!(name: "Primary", creator:)
      get "/referrals/#{link.slug}"

      expect(User::Session.order(:id).last).to be_unverified

      get root_path

      assert_select "section.hcb-welcome", count: 0
    end

    it "links to sign-in for a visitor who previously signed in" do
      cookies[:hcb_signed_in_before] = "1"
      get root_path

      assert_select "section.hcb-welcome[aria-label='Welcome back']" do
        assert_select "a[href=?]:not([data-modal])", auth_users_path, text: "Sign in to HCB"
        assert_select "button[aria-label='Dismiss sign-in reminder']"
      end
    end

    it "presents the funder and AI safety guides as internal pages" do
      get root_path

      assert_select "#questions a.btn[href=?]", ai_safety_path, text: "HCB for AI safety teams"

      assert_select "#questions details a[href=?]", ai_safety_grantmakers_path, text: "the guide for grantmakers"

      assert_select ".hcb-subnav a use[href='#hcb-er']", count: 0
      assert_select ".hcb-sub-links a[href=?]", funders_path
      assert_select ".hcb-sub-links a[href=?]", ai_safety_path
      [funders_path, ai_safety_path, ai_safety_grantmakers_path].each do |path|
        assert_select "a[href=?][target]", path, count: 0
        assert_select "a[href=?][rel]", path, count: 0
      end
    end

    it "keeps sign-up, prefilled email and safe return destinations" do
      get root_path(signup: true, email: "alex@example.com", return_to: security_path)

      expect(response).to redirect_to(auth_users_path(signup: true, email: "alex@example.com", return_to: security_path))
      follow_redirect!
      assert_select "h1", text: "Sign up for HCB"
      assert_select "input#email[value=?]", "alex@example.com"
      assert_select "input#login_return_to[value=?]", security_path
      assert_select "a[href=?]", auth_users_path(return_to: security_path), text: "Sign in"

      get home_path(email: "alex@example.com", return_to: "https://example.org/")
      follow_redirect!
      assert_select "input#login_return_to[value]", count: 0
    end

    it "uses the existing security key flow when that was the last login method" do
      user = create(:user)
      create_webauthn_credential(user:)
      create(:login, user:, authentication_factors: { webauthn: true })

      login = sign_in_from_home(user)
      expect(response).to redirect_to(security_key_login_path(login))
      follow_redirect!
      assert_select "form[data-controller=webauthn-auth]"
      assert_select "a[href=?]", choose_login_preference_login_path(login), text: "Sign in another way"
    end

    it "completes email sign-in from the home page and shows the dashboard" do
      user = create(:user, phone_number: "+18556254225")
      login = sign_in_from_home(user)
      expect(response).to redirect_to(email_login_path(login))
      follow_redirect!
      assert_select "form[action=?] input[autocomplete=one-time-code]", complete_login_path(login)

      post complete_login_path(login), params: { method: "email", login_code: ActionMailer::Base.deliveries.last.subject.delete_prefix("HCB Login Code: ") }
      expect(response).to redirect_to(root_path)
      marker = Array(response.headers["set-cookie"]).find { |cookie| cookie.start_with?("hcb_signed_in_before=") }
      expect(marker).to start_with("hcb_signed_in_before=1;")
      expect(marker.downcase).to include("expires=", "httponly", "samesite=lax")
      follow_redirect!
      assert_select "h1", text: /Welcome to HCB/
      assert_select ".hcb-welcome", count: 0
      assert_select "[data-menu-placement-value=bottom-start]:has([name=header-logo]) .menu__content a[href=?]", home_path, text: "HCB home page"

      get auth_users_path(return_to: home_path)
      assert_select "a", text: "Sign out" do |links|
        expect(links.first["href"]).to eq(logout_users_path(switch_account: true, return_to: home_path))
      end

      delete logout_users_path(switch_account: true, return_to: home_path)
      expect(response).to redirect_to(auth_users_path(return_to: home_path, require_reload: true))
      follow_redirect!
      assert_select "h1", text: "Sign in to HCB"

      get root_path
      expect(cookies["session_token"]).to be_blank
      assert_select ".hcb-welcome a[href=?]", auth_users_path, text: "Sign in to HCB"
    end
  end

  describe "GET /home" do
    it "renders the marketing home with sign-in and local section links" do
      get home_path

      expect(response).to have_http_status(:ok)
      assert_select "h1", text: /Raise more through\s+fiscal sponsorship/
      assert_select ".hcb-subnav a[href='#fees']", text: "Pricing"
      assert_select ".hcb-welcome", count: 0
      assert_select ".hcb-sub-signin[href=?]:not([data-modal])", auth_users_path, text: "Sign in"
      assert_select "button[aria-label='Freeze sample card'][aria-pressed=false]" do
        assert_select ".hcb-card-ready", text: /Done using this card/
        assert_select ".hcb-card-frozen", text: "Frozen. Unfreeze anytime."
      end
    end

    it "pairs each tour choice with its animation and links to the real ledger from Share your books" do
      get home_path

      %w[donations integrations cards reimbursements contractors books].each do |panel|
        assert_select ".hcb-choice button[data-show=?][aria-controls=?]", panel, "hc-t-#{panel}"
        assert_select ".hcb-demo [data-img=?] [data-controller=home--story]", panel
      end
      assert_select ".hcb-demo [data-img=donations] [data-step]", count: 3
      assert_select ".hcb-demo [data-img=integrations] [data-step]", count: 4
      assert_select "#hc-t-integrations a[href=?]", docs_api_index_path
      assert_select ".gift-counter span:last-child", text: "$1,275.00"
      assert_select ".hcb-choice button[data-show=cards]", text: /Issue team cards/
      assert_select ".gift-receipts .receipts-gallery .receipt--card"
      assert_select ".hcb-directory", text: /Browse all projects/
      assert_select ".hcb-choice button[data-show=reimbursements]", text: /Reimburse volunteers/
      assert_select ".hcb-choice button[data-show=contractors]", text: /Pay contractors/
      assert_select "#how-it-works a[href='https://hcb.hackclub.com/reboot']", count: 1
      assert_select "#hc-t-books a[href='https://hcb.hackclub.com/reboot']"
    end

    it "welcomes returning visitors without a session token" do
      cookies[:hcb_signed_in_before] = "1"
      get home_path

      assert_select ".hcb-welcome a[href=?]:not([data-modal])", auth_users_path, text: "Sign in to HCB"
    end

    it "offers the dashboard and Apply without a login form to signed-in users" do
      user = create(:user, verified: true, phone_number: "+18556254225")
      session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
      set_session_cookie(session)

      cookies[:hcb_signed_in_before] = "1"
      get home_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Robots-Tag"]).to be_nil
      assert_select ".hcb-welcome", count: 0
      assert_select "h1", text: /Raise more through\s+fiscal sponsorship/
      assert_select ".hcb-subnav a[href=?]", root_path, text: "Dashboard"
      assert_select ".hcb-subnav a[href=?]", new_application_path, text: "Apply"
      assert_select "form[action=?]", logins_path, count: 0

      get root_path
      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Robots-Tag"]).to eq("none")
      assert_select "h1", text: /Welcome to HCB/
      assert_select ".hcb-subnav", count: 0
    end

    it "serves the marketing home at / when the session cookie has expired" do
      user = create(:user, verified: true)
      expired_session = create(:user_session, user:, verified: true, expiration_at: 1.minute.ago)
      set_session_cookie(expired_session)

      get root_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Robots-Tag"]).to be_nil
      assert_select "h1", text: /Raise more through\s+fiscal sponsorship/
    end

    it "still redirects unverified FIRST users from / to the FIRST dashboard without redirecting /home" do
      user = create(:user, verified: false)
      user.affiliations.create!(name: "first", metadata: { "league" => "frc", "team_number" => "9999" })
      unverified_session = create(:user_session, user:, verified: false, expiration_at: 1.hour.from_now)
      set_session_cookie(unverified_session)

      get root_path
      expect(response).to redirect_to(first_index_path)

      get home_path
      expect(response).to have_http_status(:ok)
      assert_select "h1", text: /Raise more through\s+fiscal sponsorship/
    end
  end

  describe "GET /branding" do
    it "emits an absolute Open Graph image URL for social previews" do
      get branding_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('meta property="og:image" content="https://hcb.hackclub.com/brand/hcb-icon-icon-original.png"')
    end
  end

  describe "GET /roles" do
    it "is indexable" do
      get roles_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Robots-Tag"]).to be_nil
    end
  end
end
