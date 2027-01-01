# frozen_string_literal: true

require "rails_helper"

# How apps get v5 tokens: the consent screen, the device page, and the tokens
# people make themselves.
RSpec.describe "Approving v5 API access", type: :request do
  let_it_be(:event) { create(:event, is_public: false) }
  let_it_be(:user) { create(:user) }
  before_all { create(:organizer_position, user:, event:, role: :manager) }

  let(:application) { v5_application.tap { |application| application.update!(confidential: false) } }
  let(:verifier) { SecureRandom.urlsafe_base64(64) }
  let(:request_params) do
    { client_id: application.uid, redirect_uri: "https://app.example.com/callback", response_type: "code", scope: "tags:read tags:write",
      code_challenge: Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false), code_challenge_method: "S256" }
  end

  before do
    skip "about HTTP" if V5Helpers.mcp?
    authz_sign_in(user)
  end

  def approve(**choices) = post("/api/v4/oauth/authorize", params: request_params.merge(choices))

  def exchange(**changes)
    code = Rack::Utils.parse_query(URI(response.location).query)["code"]
    post "/api/v4/oauth/token", params: { grant_type: "authorization_code", code:, client_id: application.uid, redirect_uri: request_params[:redirect_uri], code_verifier: verifier }.merge(changes)
    response.parsed_body
  end

  def refresh(token) = post("/api/v4/oauth/token", params: { grant_type: "refresh_token", refresh_token: token, client_id: application.uid }) && response.parsed_body

  describe "the consent screen" do
    it "asks which organizations, and how much" do
      get "/api/v4/oauth/authorize", params: request_params
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(event.name, "payment_limit", "See and change tags")
    end

    it "keeps the same approval through every token" do
      approve(all_organizations: "false", organization_ids: [event.public_id], payment_limit: "$1,000.50")
      authorization = ApiAuthorization.last
      expect(authorization).to have_attributes(payment_limit_cents: 1_000_50, all_organizations: false, user:)
      tokens = exchange
      expect(ApiToken.last).to have_attributes(api_authorization: authorization)
      expect(ApiToken.last.scopes.to_a).to eq(%w[tags:read tags:write])

      tokens = refresh(tokens["refresh_token"])
      expect(ApiToken.last.api_authorization).to eq(authorization)
      v5_request "tags.list", token: tokens["access_token"]
      expect(response).to have_http_status(:ok)

      authorization.revoke!
      expect(refresh(tokens["refresh_token"])["error"]).to eq("invalid_grant")
    end

    it "never skips the screen for an app that already has a token" do
      application.update!(confidential: true)
      create(:api_token, user:, application_id: application.id, scopes: "tags:read tags:write", expires_in: 1.day)
      get "/api/v4/oauth/authorize", params: request_params
      expect(response).to have_http_status(:ok)
      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    it "approves nothing when the choices are wrong" do
      [{ all_organizations: "false" }, { all_organizations: "false", organization_ids: [create(:event, is_public: false).public_id] }, { payment_limit: "lots" }, { payment_limit: "0" }].each do |choices|
        expect { approve(**choices) }.not_to change(Doorkeeper::AccessGrant, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end
      expect(ApiAuthorization.count).to eq(0)
    end

    it "has no client credentials" do
      application.update!(confidential: true)
      application.renew_secret
      application.save!
      post "/api/v4/oauth/token", params: { grant_type: "client_credentials", client_id: application.uid, client_secret: application.plaintext_secret }
      expect(response.parsed_body["error"]).to be_present
      expect(ApiToken.count).to eq(0)
    end

    it "ends the approval when the app signs out" do
      approve
      tokens = exchange
      post "/api/v4/oauth/revoke", params: { token: tokens["access_token"], client_id: application.uid }
      expect(ApiAuthorization.last).to be_revoked
    end

    it "ends the approval when the person removes the app" do
      approve
      exchange
      delete "/users/revoke/#{application.id}"
      expect(ApiAuthorization.last).to be_revoked
    end
  end

  describe "AI apps" do
    let(:application) { v5_application(mcp: true) }
    let(:request_params) { super().merge(scope: "mcp", redirect_uri: "http://localhost:3000/callback") }

    it "gets what the person picks, never what it asks for" do
      approve(access: "read")
      tokens = exchange
      authorization = ApiAuthorization.last
      expect(authorization.scope_list).to include("mcp", "transactions:read")
      expect(authorization.scope_list).not_to include("transactions:write", "payment_details:read")
      expect(authorization.expires_at).to be_within(1.minute).of(90.days.from_now)
      expect(ApiToken.by_token(tokens["access_token"]).api_authorization).to eq(authorization)
    end

    it "keeps the old tools for people who don't have the flag" do
      application
      Flipper.disable(:mcp_v5_2026)
      approve
      exchange
      expect(ApiToken.last).to have_attributes(api_authorization: nil)
      expect(ApiToken.last.scopes.to_a).to eq(["mcp"])
    end
  end

  describe "the device page" do
    it "asks before it approves, and passes the approval on" do
      post "/api/v4/oauth/authorize_device", params: { client_id: application.uid, scope: "tags:read" }
      device = response.parsed_body
      post "/api/v4/oauth/device", params: { user_code: device["user_code"] }
      expect(response.body).to include("Only connect if the device")
      expect(ApiAuthorization.count).to eq(0)

      post "/api/v4/oauth/device", params: { user_code: device["user_code"], approve: "true", all_organizations: "false", organization_ids: [event.public_id] }
      post "/api/v4/oauth/token", params: { grant_type: "urn:ietf:params:oauth:grant-type:device_code", device_code: device["device_code"], client_id: application.uid }

      expect(ApiToken.last).to have_attributes(api_authorization: ApiAuthorization.last)
      expect(ApiAuthorization.last.organizations).to eq([event])
    end
  end

  describe "personal tokens" do
    def create_token(**changes)
      post "/my/api_access", params: { name: "Script", scopes: ["tags:read"], expires_in_days: 30, all_organizations: "true" }.merge(changes)
    end

    before { allow_any_instance_of(ApiAuthorizationsController).to receive(:enforce_sudo_mode).and_return(true) }

    it "shows the token once, and it works until it's revoked" do
      create_token
      token = response.body[/hcb_[\w-]+/]
      authorization = ApiAuthorization.last
      expect(authorization.token_last_four).to eq(token.last(4))

      v5_request("token.retrieve", token:)
      expect(v5_body).to include(kind: "personal_access_token", name: "Script")

      get "/my/api_access"
      expect(response.body).to include("Script", authorization.token_last_four)
      expect(response.body).not_to include(token)
      post "/my/api_access/#{authorization.public_id}/revoke"
      get "/api/v5/token", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "needs a name, an end and scopes, and can't be for AI apps or staff" do
      [{ name: "" }, { scopes: [] }, { expires_in_days: "" }, { expires_in_days: 400 }, { scopes: ["mcp"] }, { scopes: ["admin:read"] }, { scopes: ["nope"] }].each do |changes|
        create_token(**changes)
        expect(response).to have_http_status(:unprocessable_content), changes.inspect
      end
      expect(ApiToken.count).to eq(0)
    end

    it "asks the person to prove it's them" do
      allow_any_instance_of(ApiAuthorizationsController).to receive(:enforce_sudo_mode).and_call_original
      allow_any_instance_of(ApiAuthorizationsController).to receive(:enforce_sudo_mode) { |controller| controller.head(:unauthorized) && false }
      create_token
      expect(ApiAuthorization.count).to eq(0)
    end

    it "can't be made or seen while impersonating" do
      allow_any_instance_of(User::Session).to receive(:impersonated?).and_return(true)
      create_token
      expect(response).to redirect_to("/")
      expect(ApiAuthorization.count).to eq(0)
    end
  end
end
