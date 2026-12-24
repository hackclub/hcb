# frozen_string_literal: true

require "rails_helper"

RSpec.describe WebauthnCredentialsController do
  include SessionSupport
  include WebAuthnSupport

  let(:owner) { create(:user) }

  def register(user)
    get(:register_options, params: { user_id: user.friendly_id, type: "platform" }, format: :json)
    challenge = response.parsed_body.fetch("challenge")

    post(:create, params: {
           user_id: user.friendly_id,
           type: "platform",
           name: "Test key",
           credential: webauthn_client.create(challenge:).to_json,
         })
  end

  shared_examples "can register a security key" do
    it "returns registration options and saves the key" do
      get(:register_options, params: { user_id: owner.friendly_id, type: "platform" }, format: :json)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["challenge"]).to be_present
      expect(response.parsed_body.dig("user", "id")).to eq(owner.reload.webauthn_id)
      expect(response.parsed_body.dig("authenticatorSelection", "residentKey")).to eq("preferred")
      expect(response.parsed_body.dig("authenticatorSelection", "userVerification")).to eq("preferred")

      expect { register(owner) }.to change { owner.webauthn_credentials.count }.by(1)
      expect(flash[:success]).to eq("Registered security key!")

      get(:register_options, params: { user_id: owner.friendly_id, type: "platform" }, format: :json)
      excluded_ids = response.parsed_body.fetch("excludeCredentials").map { |cred| cred["id"] }
      expect(excluded_ids).to include(owner.webauthn_credentials.last.webauthn_id)
    end
  end

  shared_examples "cannot register a security key" do
    it "refuses registration options" do
      get(:register_options, params: { user_id: owner.friendly_id, type: "platform" }, format: :json)

      expect(response).to have_http_status(:redirect)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(owner.reload.webauthn_id).to be_nil
    end

    it "refuses to save a key" do
      # A valid challenge in the session, so only authorization stops the save.
      challenge = Base64.urlsafe_encode64(SecureRandom.random_bytes(32), padding: false)
      session[:webauthn_challenge] = challenge

      expect {
        post(:create, params: {
               user_id: owner.friendly_id,
               type: "platform",
               credential: webauthn_client.create(challenge:).to_json,
             })
      }.not_to change(WebauthnCredential, :count)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end
  end

  context "as the account owner" do
    before { create_session(owner, verified: true) }

    include_examples "can register a security key"
  end

  context "as an admin" do
    before { create_session(create(:user, :make_admin), verified: true) }

    include_examples "cannot register a security key"
  end

  context "as an auditor" do
    before { create_session(create(:user, :make_auditor), verified: true) }

    include_examples "cannot register a security key"
  end

  context "as another user" do
    before { create_session(create(:user), verified: true) }

    include_examples "cannot register a security key"
  end

  describe "#create" do
    it "registers a security key and only accepts the challenge once" do
      user = create(:user)
      create_session(user, verified: true)

      get(:register_options, params: { user_id: user.id, type: "platform" })
      challenge = session[:webauthn_challenge]

      register = -> {
        post(
          :create,
          params: {
            user_id: user.id,
            type: "platform",
            name: "Test key",
            credential: JSON.dump(webauthn_client.create(challenge:)),
          }
        )
      }

      expect(&register).to change { user.webauthn_credentials.count }.by(1)
      expect(flash[:success]).to eq("Registered security key!")

      expect(&register).not_to(change { user.webauthn_credentials.count })
      expect(response).to have_http_status(:redirect)
      expect(flash[:error]).to eq("Something went wrong registering a security key.")
    end
  end
end
