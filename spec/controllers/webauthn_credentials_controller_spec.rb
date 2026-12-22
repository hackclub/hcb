# frozen_string_literal: true

require "rails_helper"

RSpec.describe WebauthnCredentialsController do
  include SessionSupport
  include WebAuthnSupport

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
