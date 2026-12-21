# frozen_string_literal: true

require "rails_helper"

# An app that loses the response to a refresh (it was suspended, or the network
# dropped) only has its old refresh token left. That one keeps working until
# the app shows it received the new token by using it.
RSpec.describe "Refreshing OAuth tokens", type: :request do
  let(:user) { create(:user) }
  let(:application) do
    Doorkeeper::Application.create!(name: "Test App", redirect_uri: "https://example.com/callback", owner: create(:user), scopes: "read mcp")
  end
  let(:scopes) { "read" }
  let!(:old_token) { create(:api_token, user:, application:, scopes:, use_refresh_token: true) }

  def refresh(refresh_token)
    post "/api/v4/oauth/token", params: {
      grant_type: "refresh_token",
      refresh_token:,
      client_id: application.uid,
      client_secret: application.plaintext_secret,
    }
    response.parsed_body
  end

  def expect_rejected_refresh(refresh_token)
    expect { refresh(refresh_token) }.not_to change(ApiToken, :count)
    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body["error"]).to eq("invalid_grant")
  end

  it "accepts the old refresh token again if the new token was never used" do
    first = refresh(old_token.plaintext_refresh_token)
    expect(response).to have_http_status(:ok)

    second = refresh(old_token.plaintext_refresh_token)
    expect(response).to have_http_status(:ok)
    expect(second["refresh_token"]).not_to eq(first["refresh_token"])

    get "/api/v4/user", headers: { "Authorization" => "Bearer #{second["access_token"]}" }
    expect(response).to have_http_status(:ok)
  end

  it "revokes the old token once the new one is used on the API" do
    new_token = refresh(old_token.plaintext_refresh_token)
    expect(old_token.reload).not_to be_revoked

    get "/api/v4/user", headers: { "Authorization" => "Bearer #{new_token["access_token"]}" }

    expect(response).to have_http_status(:ok)
    expect(old_token.reload).to be_revoked
    expect_rejected_refresh(old_token.plaintext_refresh_token)
  end

  it "revokes the old token once the new one is refreshed" do
    new_token = refresh(old_token.plaintext_refresh_token)
    refresh(new_token["refresh_token"])

    expect(response).to have_http_status(:ok)
    expect(old_token.reload).to be_revoked
    expect(ApiToken.by_token(new_token["access_token"])).not_to be_revoked
  end

  it "revokes both tokens when signing out before using the new one" do
    new_token = refresh(old_token.plaintext_refresh_token)

    post "/api/v4/oauth/revoke", params: { token: new_token["access_token"], client_id: application.uid, client_secret: application.plaintext_secret }

    expect(response).to have_http_status(:ok)
    expect(ApiToken.where(user:)).to all(be_revoked)
    expect_rejected_refresh(old_token.plaintext_refresh_token)
  end

  it "doesn't accept either refresh token after the user is locked" do
    new_token = refresh(old_token.plaintext_refresh_token)
    user.lock!

    expect_rejected_refresh(old_token.plaintext_refresh_token)
    expect_rejected_refresh(new_token["refresh_token"])
  end

  it "doesn't store the old refresh token in plain text" do
    new_token = refresh(old_token.plaintext_refresh_token)

    stored = ApiToken.by_token(new_token["access_token"]).previous_refresh_token
    expect(stored).to be_present
    expect(stored).not_to eq(old_token.plaintext_refresh_token)
  end

  context "with an MCP token" do
    let(:scopes) { "mcp" }

    it "revokes the old token once the new one is used on the MCP server" do
      new_token = refresh(old_token.plaintext_refresh_token)
      expect(old_token.reload).not_to be_revoked

      post "/mcp",
           params: { jsonrpc: "2.0", id: 1, method: "ping" }.to_json,
           headers: { "Authorization" => "Bearer #{new_token["access_token"]}", "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }

      expect(response).to have_http_status(:ok)
      expect(old_token.reload).to be_revoked
    end
  end
end
