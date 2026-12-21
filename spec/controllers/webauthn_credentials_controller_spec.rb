# frozen_string_literal: true

require "rails_helper"

RSpec.describe WebauthnCredentialsController do
  include SessionSupport

  describe "#register_options" do
    it "lets a user register a passkey on their own account" do
      user = create(:user)
      create_session(user, verified: true)

      get(:register_options, params: { user_id: user.slug, type: "platform" })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("user", "id")).to eq(user.reload.webauthn_id)
    end

    it "doesn't let an auditor register a passkey on someone else's account" do
      auditor = create(:user, access_level: :auditor)
      victim = create(:user)
      create_session(auditor, verified: true)

      get(:register_options, params: { user_id: victim.slug, type: "platform" })

      expect(response).not_to have_http_status(:ok)
      expect(victim.reload.webauthn_id).to be_nil
    end
  end
end
