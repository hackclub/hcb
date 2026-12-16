# frozen_string_literal: true

require "rails_helper"

RSpec.describe "LoginsController", type: :request do
  let(:creator) { create(:user, verified: true) }
  let(:program) { Referral::Program.create!(name: "Referral test program", creator:) }
  let(:link)    { program.links.create!(name: "Primary", creator:) }

  describe "GET /" do
    it "offers sign-in and a new application when logged out" do
      get root_path
      follow_redirect!

      assert_select "form[action=?] input[type=email][required]", logins_path
      assert_select "a[href=?]", "https://hackclub.com/fiscal-sponsorship", text: /How fiscal sponsorship works/
      assert_select "a[href=?]", new_application_path, text: /Apply for HCB/
      assert_select "a[href=?]", auth_users_path(signup: true), text: "Sign up"
    end

    it "keeps the sign-up option when arriving from the homepage" do
      get root_path(signup: true)
      follow_redirect!

      assert_select "h2", text: "Sign up for HCB"
      assert_select "a[href=?]", auth_users_path, text: "Sign in"
    end
  end

  describe "GET /users/auth" do
    it "preserves referral details and the return destination on the existing login page" do
      get auth_users_path(referral: link.slug, return_to: apply_path)

      assert_select ".login-home", count: 0
      assert_select "input#login_referral_link_id[value=?]", link.slug
      assert_select "input#login_return_to[value=?]", apply_path
    end

    it "keeps application verification separate from the homepage" do
      get auth_users_path(purpose: "application", return_to: apply_path)

      expect(response.body).to include("Verify your email")
      assert_select "input#login_return_to[value=?]", apply_path
    end
  end

  describe "POST /logins" do
    it "binds a prior referral click to the user signing in" do
      get "/referrals/#{link.slug}"
      attribution = Referral::Attribution.last
      expect(attribution.user).to be_nil

      email = "referred-#{SecureRandom.hex(4)}@example.invalid"
      post "/logins", params: { email:, login: { return_to: "/" } }

      expect(attribution.reload.user).to eq(User.find_by(email:))
    end

    # `#create` rescues everything and redirects to the auth page, so a nil
    # session would surface as a confusing flash rather than a 500.
    it "completes for a visitor who never clicked a referral link and so has no session" do
      email = "direct-#{SecureRandom.hex(4)}@example.invalid"

      expect {
        post "/logins", params: { email:, login: { return_to: "/" } }
      }.to change { Login.count }.by(1)

      expect(response).not_to redirect_to(auth_users_path)
    end
  end
end
