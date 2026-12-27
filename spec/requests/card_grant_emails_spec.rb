# frozen_string_literal: true

require "rails_helper"

# The address a card grant was sent to is for the org's members and staff
# (CardGrantPolicy#view_email?). Readers see the grant's purpose and the
# grantee's name. CardGrant#email is declared sensitive, so these renders also
# fail if any other part of the page shows it without asking the rule.
RSpec.describe "Card grant emails", type: :request do
  # Built once for the file and found again in each example; the one example
  # that changes the grant rolls back after itself.
  let_it_be(:event) { authz_org(:with_positive_balance, plan_type: Event::Plan::HackClubAffiliate) }
  let_it_be(:card_grant) { create(:card_grant, event:, email: "grantee@example.com", purpose: "Robotics parts") }

  { reader: false, member: true, manager: true, auditor: true, admin: true }.each do |persona, sees_email|
    describe "as #{persona}" do
      let_it_be(:user) { authz_user(persona, event) }

      def search_grants(query)
        get event_card_grant_card_overview_path(event, q: query), headers: { "Turbo-Frame" => "card_grant_card_overview" }
        expect(response).to have_http_status(:ok)
        response.body.include?("Robotics parts")
      end

      before { authz_sign_in(user) }

      it "#{sees_email ? "finds" : "doesn't find"} a grant by its email in the org's grant search" do
        expect(search_grants("grantee@example")).to be(sees_email)
      end

      it "finds a grant by its purpose in the org's grant search" do
        expect(search_grants("Robotics")).to be(true)
      end

      # The grant page loads its spending in a frame; outside one, the team
      # is sent to the grant page.
      it "#{sees_email ? "shows" : "doesn't show"} the email on the grant's spending page" do
        get spending_card_grant_path(card_grant, frame: true)

        expect(response).to have_http_status(:ok)
        expect(response.body.include?("grantee@example.com")).to be(sees_email)
      end

      it "#{sees_email ? "names" : "doesn't name"} the email while the grant waits to be activated" do
        card_grant.update!(stripe_card: nil)

        get card_grant_path(card_grant)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("invitation")
        expect(response.body.include?("grantee@example.com")).to be(sees_email)
      end
    end
  end

  # v4 staff access needs an admin-scoped token, so these are the org's own.
  { reader: false, member: true }.each do |persona, sees_email|
    it "#{sees_email ? "includes" : "leaves out"} the email in v4's card grant for a #{persona}" do
      get api_v4_card_grant_path(card_grant.public_id), headers: authz_v4_headers(authz_user(persona, event))

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.key?("email")).to be(sees_email)
      expect(response.parsed_body["email"]).to eq("grantee@example.com") if sees_email
    end
  end
end
