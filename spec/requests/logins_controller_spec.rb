# frozen_string_literal: true

require "rails_helper"

RSpec.describe "LoginsController", type: :request do
  include WebAuthnSupport

  let_it_be(:creator) { create(:user, verified: true) }
  let(:program) { Referral::Program.create!(name: "Referral test program", creator:) }
  let(:link)    { program.links.create!(name: "Primary", creator:) }

  describe "login photos" do
    it "keeps one project through sign-in and clears the selection on success" do
      user = create(:user)
      login = create(:login, user:)

      get auth_users_path
      slug = session[:login_project]
      expect(slug).to be_present
      expect(response.body).to include(event_ledger_path(slug))

      travel 6.minutes
      get choose_login_preference_login_path(login)
      expect(response.body).to include(event_ledger_path(slug))

      code = create(:login_code, user:)
      post complete_login_path(login), params: { method: "email", login_code: code.code }
      expect(login.reload).to be_complete
      expect(session[:login_project]).to be_nil
    end

    it "shows a referral program's background without a project caption" do
      program.update!(background_image_url: "https://example.com/program.jpg")
      login = create(:login, referral_link: link)

      get choose_login_preference_login_path(login)
      expect(response.body).to include(program.background_image_url)
      expect(response.body).not_to include("login-photo__caption")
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

  describe "POST /logins/passkey" do
    let(:user) do
      create(:user, phone_number: "+18556254225").tap do |u|
        create_webauthn_credential(user: u)
      end
    end

    it "binds a prior referral click to the user signing in with a passkey" do
      get "/referrals/#{link.slug}"
      attribution = Referral::Attribution.last
      expect(attribution.user).to be_nil

      get "/logins/passkey_options"
      challenge = response.parsed_body.fetch("challenge")
      credential = get_passkey_credential(user:, challenge:, user_verified: true, sign_count: 0)

      post "/logins/passkey", params: { credential: JSON.dump(credential) }

      expect(response).to redirect_to(root_path)
      expect(attribution.reload.user).to eq(user)
    end

    # A returning user skips the method picker for the second factor they used last
    it "takes a 2fa user through their usual second factor, and not a second passkey" do
      user.update!(use_two_factor_authentication: true)
      create(:login, user:, authenticated_with_webauthn: true, authenticated_with_email: true)

      get "/logins/passkey_options"
      credential = get_passkey_credential(user:, challenge: response.parsed_body.fetch("challenge"), user_verified: true, sign_count: 0)
      post "/logins/passkey", params: { credential: JSON.dump(credential) }

      login = user.logins.last
      expect(response).to redirect_to(email_login_path(login))
      expect(response).to have_http_status(:temporary_redirect)

      # A second passkey assertion adds nothing
      get "/users/webauthn/auth_options", params: { email: user.email }
      again = get_passkey_credential(user:, challenge: response.parsed_body.fetch("challenge"), user_verified: true, sign_count: 0)
      post "/logins/#{login.hashid}/complete", params: { method: "webauthn", credential: JSON.dump(again) }
      expect(login.reload).not_to be_complete

      perform_enqueued_jobs { post email_login_path(login) }
      login_code = ActionMailer::Base.deliveries.last.subject.delete_prefix("HCB Login Code: ")
      post "/logins/#{login.hashid}/complete", params: { method: "email", login_code: }
      expect(login.reload).to be_complete
    end

    it "offers an autofillable authenticator code field after passkey sign-in" do
      user.update!(use_two_factor_authentication: true)
      totp = user.create_totp!(aasm_state: :verified)
      create(:login, user:, authenticated_with_webauthn: true, authenticated_with_totp: true)

      get "/logins/passkey_options"
      credential = get_passkey_credential(user:, challenge: response.parsed_body.fetch("challenge"), user_verified: true)
      post "/logins/passkey", params: { credential: JSON.dump(credential) }

      login = user.logins.last
      expect(response).to redirect_to(totp_login_path(login))
      follow_redirect!

      assert_select "form[action=?]", complete_login_path(login) do
        assert_select "label[for=one-time-code]", text: "One-time code"
        assert_select "input#one-time-code[name=code][autocomplete=one-time-code][inputmode=numeric][maxlength='6']"
        assert_select "[data-1p-ignore], [data-op-ignore]", count: 0
      end

      post complete_login_path(login), params: { method: "totp", code: ROTP::TOTP.new(totp.secret).now }
      expect(login.reload).to be_complete
    end

    it "rejects replaying the original challenge cookie even for a synced passkey with sign_count 0" do
      original_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new

      get "/logins/passkey_options"
      challenge = response.parsed_body.fetch("challenge")
      original_cookie = cookies["passkey_challenges"]
      credential = get_passkey_credential(user:, challenge:, user_verified: true, sign_count: 0)

      post "/logins/passkey", params: { credential: JSON.dump(credential) }
      expect(response).to redirect_to(root_path)
      expect(user.logins.count).to eq(1)

      # Replay the exact original cookie and assertion (e.g. captured request or concurrent race)
      cookies["passkey_challenges"] = original_cookie
      post "/logins/passkey", params: { credential: JSON.dump(credential) }
      expect(response).to redirect_to(auth_users_path)
      expect(flash[:error]).to eq("Your passkey sign-in expired. Please try again.")
      expect(user.logins.count).to eq(1)
    ensure
      Rails.cache = original_cache
    end

    it "fails closed if the challenge is evicted from the cache before completion" do
      original_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new

      get "/logins/passkey_options"
      challenge = response.parsed_body.fetch("challenge")
      credential = get_passkey_credential(user:, challenge:, user_verified: true, sign_count: 0)

      Rails.cache.clear

      post "/logins/passkey", params: { credential: JSON.dump(credential) }
      expect(response).to redirect_to(auth_users_path)
      expect(flash[:error]).to eq("Your passkey sign-in expired. Please try again.")
      expect(user.logins).to be_empty
    ensure
      Rails.cache = original_cache
    end

    it "signs in only one of two concurrent requests answering the same challenge" do
      original_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new

      get "/logins/passkey_options"
      challenge = response.parsed_body.fetch("challenge")
      challenge_cookie = cookies["passkey_challenges"]
      credential = JSON.dump(get_passkey_credential(user:, challenge:, user_verified: true, sign_count: 0))

      # Hold each request where it consumes the challenge until the other has
      # got there too, so neither has finished when the other checks.
      both_arrived = Concurrent::CyclicBarrier.new(2)
      raced = Concurrent::AtomicBoolean.new(true)
      allow(Rails.cache).to receive(:delete).and_wrap_original do |delete, key, *rest|
        raced.make_false if key.start_with?("passkey_challenge:") && !both_arrived.wait(10)
        delete.call(key, *rest)
      end

      locations = Array.new(2) {
        Thread.new do
          browser = open_session
          browser.cookies["passkey_challenges"] = challenge_cookie
          browser.post "/logins/passkey", params: { credential: }
          browser.response.location
        end
      }.map(&:value)

      expect(raced).to be_true
      expect(locations).to contain_exactly(root_url, auth_users_url)
      expect(user.logins.count).to eq(1)
    ensure
      Rails.cache = original_cache
    end
  end

  describe "GET /logins/:id" do
    it "offers available sign-in methods and a separate backup code link" do
      user = create(:user)
      user.create_totp!
      user.backup_codes.create!(code: "backup-code").mark_active!
      login = create(:login, user:)
      options = -> { Nokogiri::HTML(response.body).css("button[name=login_preference]").map { |button| button["value"] } }

      get "/logins/#{login.hashid}"
      expect(options.call).to contain_exactly("email", "totp")
      expect(response.body).to include(backup_code_login_path(login))

      user.webauthn_credentials.create!(webauthn_id: "AQID", name: "Key", public_key: "x", sign_count: 0, authenticator_type: :platform)
      get "/logins/#{login.hashid}"
      expect(options.call).to contain_exactly("email", "totp", "webauthn")
    end
  end
end
