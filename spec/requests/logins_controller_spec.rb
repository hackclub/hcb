# frozen_string_literal: true

require "rails_helper"

RSpec.describe "LoginsController", type: :request do
  let_it_be(:creator) { create(:user, verified: true) }
  let(:program) { Referral::Program.create!(name: "Referral test program", creator:) }
  let(:link)    { program.links.create!(name: "Primary", creator:) }

  it "shows the Hack Club eyebrow on the standalone sign-in page" do
    get auth_users_path

    assert_select ".eyebrow", text: "Hack Club"
  end

  it "carries the referral and return destination from the home page through sign-in and sign-up" do
    get root_path, params: { referral: link.slug, return_to: apply_path }

    sign_in_path = auth_users_path(referral: link.slug, return_to: apply_path)
    assert_select ".hcb-sub-signin[href=?]", sign_in_path
    get sign_in_path
    assert_select "input#login_referral_link_id[value=?]", link.slug
    assert_select "input#login_return_to[value=?]", apply_path
    assert_select "a[href=?]", auth_users_path(signup: true, referral: link.slug, return_to: apply_path), text: "Sign up"
  end

  it "keeps application verification on the existing login page" do
    get auth_users_path(purpose: "application", return_to: apply_path)

    assert_select ".apply-login h1", text: "Sign in to HCB"
    assert_select "p", text: /Verify your email to save your application/
    assert_select "input#login_purpose[value=application]"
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

    # Each list would otherwise get its own `logins/email` throttle key while
    # still finding the same user.
    it "doesn't look up a user from a list of emails" do
      user = create(:user)

      expect {
        post "/logins", params: { email: [user.email, "decoy@example.invalid"], login: { return_to: "/" } }
      }.not_to(change { Login.count })

      expect(response).to redirect_to(auth_users_path)
    end
  end

  describe "POST /logins/complete" do
    let(:user) { create(:user) }
    let(:login) { create(:login, user:) }
    let(:totp) { user.create_totp! }

    it "ignores a Login id sent as a param" do
      post "/logins/complete?id=#{login.hashid}", params: { method: "totp", code: ROTP::TOTP.new(totp.secret, issuer: User::Totp::ISSUER).now }

      expect(response).to redirect_to(auth_users_path)
      expect(login.reload).to be_incomplete
    end

    # Asking for passkey options remembers the email before checking that it has an account.
    it "asks for another try when the remembered email has no account" do
      get "/users/webauthn/auth_options", params: { email: "nobody-#{SecureRandom.hex(4)}@example.invalid" }
      expect(response).to have_http_status(:not_found)

      expect { post "/logins/complete" }.not_to(change { Login.count })

      expect(response).to redirect_to(auth_users_path)
      expect(flash[:error]).to eq("Please try again.")
    end

    it "still accepts the id in the path" do
      post "/logins/#{login.hashid}/complete", params: { method: "totp", code: ROTP::TOTP.new(totp.secret, issuer: User::Totp::ISSUER).now }

      expect(login.reload).to be_complete
    end
  end
end
