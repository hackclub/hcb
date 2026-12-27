# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Organization access", type: :request do
  let_it_be(:private_org) { create(:event, is_public: false) }

  %i[event_path event_transactions_path event_transactions_list_path].each do |route|
    describe route do
      it "sends signed-out visitors to sign in without revealing whether the organization exists" do
        [private_org, "missing-organization"].each do |org|
          get public_send(route, org)

          expect(response).to redirect_to(auth_users_path(return_to: request.original_url, require_reload: true))
          expect(flash[:error]).to be_nil
        end
      end

      it "shows the same error to a signed-in nonmember for private and missing organizations" do
        authz_sign_in(create(:user))

        [private_org, "missing-organization"].each do |org|
          get public_send(route, org)

          expect(response).to redirect_to(root_path)
          expect(flash[:error]).to eq("We couldn’t find that organization!")
        end
      end
    end
  end

  it "still sends an invited user to their pending invitation before checking membership" do
    invite = create(:organizer_position_invite, event: private_org)
    authz_sign_in(invite.user)

    get event_transactions_path(private_org)

    expect(response).to redirect_to(invite)
  end

  %i[event_transactions_path event_transactions_list_path].each do |route|
    it "still rejects anonymous filters on a public organization's #{route}" do
      get public_send(route, create(:event, is_public: true), start: "2026-01-01")

      expect(response).to have_http_status(:bad_request)
    end

    it "preserves filters on #{route} until after sign-in for private and missing organizations" do
      [private_org, "missing-organization"].each do |org|
        get public_send(route, org, start: "2026-01-01")

        expect(response).to redirect_to(auth_users_path(return_to: request.original_url, require_reload: true))
      end
    end
  end
end
