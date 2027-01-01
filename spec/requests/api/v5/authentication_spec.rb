# frozen_string_literal: true

require "rails_helper"

RSpec.describe "v5 authentication", type: :request do
  let_it_be(:user) { create(:user) }

  def retrieve(token: nil, **) = v5_request("fixtures.retrieve", path_params: { id: "fix_1" }, token:, **)


  describe "a request" do
    it "says who is calling" do
      token = v5_token(user, scopes: "tags:read")
      retrieve(token:)

      expect(response).to have_http_status(:ok)
      expect(controller).to have_attributes(current_user: user, policy_user: user, api_access: have_attributes(token: ApiToken.by_token(token)))
      expect(ApiToken.by_token(token).last_used_at).to be_present
      expect(ApiAuthorization.sole.last_used_at).to be_present
    end

    it "needs no token where the operation is anonymous" do
      retrieve
      expect(response).to have_http_status(:ok)
      expect(controller).to have_attributes(current_user: nil, api_access: nil)

      v5_request("fixtures.archive", path_params: { id: "fix_1" })
      expect(response).to be_v5_error(401, "invalid_auth")
      expect(response.headers["WWW-Authenticate"]).to eq("Bearer")
    end

    it "is refused with a token that's wrong in any way, even where none is needed" do
      authorization = v5_authorization(user, scopes: "tags:read")
      bad = {
        "unknown"               => "nope",
        "revoked"               => v5_token_for(authorization),
        "expired"               => v5_token_for(authorization),
        "from v4"               => create(:api_token, user:, scopes: "read write").plaintext_token,
        "for AI apps"           => v5_token(user, scopes: "tags:read", mcp: true),
        "of a revoked approval" => v5_token_for(v5_authorization(user, scopes: "tags:read", revoked_at: Time.current)),
        "of an ended approval"  => v5_token_for(v5_authorization(user, scopes: "tags:read", expires_at: 1.minute.ago)),
        "of a locked user"      => v5_token(create(:user, locked_at: Time.current), scopes: "tags:read"),
      }
      ApiToken.by_token(bad["revoked"]).revoke
      ApiToken.by_token(bad["expired"]).update_columns(created_at: 1.day.ago)

      bad.each do |kind, token|
        retrieve(token:)
        expect(response).to be_v5_error(401, "invalid_auth"), kind
      end

      retrieve(headers: { "Authorization" => "Basic abc" })
      expect(response).to be_v5_error(401, "invalid_auth")
    end
  end

  it "keeps v5 tokens out of v4 and the current MCP server" do
    get "/api/v4/user", headers: { "Authorization" => "Bearer #{v5_token(user, scopes: "users:read")}" }
    expect(response).to have_http_status(:unauthorized)

    post "/mcp", headers: { "Authorization" => "Bearer #{v5_token(user, scopes: "users:read", mcp: true)}" }
    expect(response).to have_http_status(:unauthorized)
  end

  describe "a token" do
    let(:application) { create(:oauth_application, :v5) }
    let(:authorization) { create(:api_authorization, user:, application:, scopes: "tags:write") }

    def exchange(application: self.application, **params)
      post "/api/v4/oauth/token", params: { client_id: application.uid, client_secret: application.plaintext_secret, **params }
      ApiToken.by_token(response.parsed_body["access_token"]) if response.successful?
    end

    def exchange_code(api_authorization: authorization, **)
      grant = Doorkeeper::AccessGrant.create!(application:, resource_owner_id: user.id, redirect_uri: application.redirect_uri, expires_in: 300, scopes: "tags:write", api_authorization:)
      exchange(grant_type: "authorization_code", code: grant.plaintext_token, redirect_uri: application.redirect_uri, **)
    end

    def exchange_device_code(api_authorization: authorization)
      grant = Doorkeeper::DeviceAuthorizationGrant::DeviceGrant.create!(application:, resource_owner_id: user.id, expires_in: 300, scopes: "tags:write", api_authorization:)
      exchange(grant_type: Doorkeeper::DeviceAuthorizationGrant::OAuth::DEVICE_CODE, device_code: grant.plaintext_device_code)
    end

    it "always belongs to the approval it came from, with its scopes" do
      first = exchange_code
      refresh_token = response.parsed_body["refresh_token"]
      refreshed = exchange(grant_type: "refresh_token", refresh_token:)

      expect([first, refreshed, exchange_device_code]).to all(have_attributes(api_authorization: authorization, scopes: contain_exactly("tags:write")))
    end

    it "isn't issued once the approval has ended" do
      exchange_code
      refresh_token = response.parsed_body["refresh_token"]
      authorization.update_columns(expires_at: 1.minute.ago)

      expect(exchange(grant_type: "refresh_token", refresh_token:)).to be_nil
      expect(response.parsed_body["error"]).to eq("invalid_grant")
      expect([exchange_code, exchange_device_code]).to all(be_nil)
    end

    it "isn't issued to a v5 app without an approval" do
      expect([exchange_code(api_authorization: nil), exchange_device_code(api_authorization: nil), exchange(grant_type: "client_credentials", scope: "tags:read")]).to all(be_nil)
      expect(ApiToken.count).to eq(0)
    end

    it "can be asked for by a device, which waits for its user" do
      post "/api/v4/oauth/authorize_device", params: { client_id: application.uid, client_secret: application.plaintext_secret, scope: "tags:read" }
      expect(response).to have_http_status(:ok)

      exchange(grant_type: Doorkeeper::DeviceAuthorizationGrant::OAuth::DEVICE_CODE, device_code: response.parsed_body["device_code"])
      expect(response.parsed_body["error"]).to eq("authorization_pending")
    end

    it "ends the approval when the app signs out" do
      token = exchange_code
      post "/api/v4/oauth/revoke", params: { token: response.parsed_body["access_token"], client_id: application.uid, client_secret: application.plaintext_secret }

      expect(token.reload).to be_revoked
      expect(authorization.reload).to be_revoked
    end
  end
end
