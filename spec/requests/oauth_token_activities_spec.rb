# frozen_string_literal: true

require "rails_helper"

RSpec.describe "OAuth token activities", type: :request do
  let_it_be(:user) { create(:user) }
  let!(:application) do
    Doorkeeper::Application.create!(name: "Acme Bot", redirect_uri: "https://example.com/callback", owner: create(:user), scopes: "read write")
  end

  around do |example|
    PublicActivity.with_tracking { example.run }
  end

  def token_activities
    PublicActivity::Activity.where(trackable_type: "ApiToken")
  end

  def sign_in_as(user)
    session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def authorize_with_code(scope: "read write")
    post "/api/v4/oauth/authorize", params: {
      client_id: application.uid,
      redirect_uri: application.redirect_uri,
      response_type: "code",
      scope:,
    }
    code = Rack::Utils.parse_query(URI(response.location).query).fetch("code")

    post "/api/v4/oauth/token", params: {
      grant_type: "authorization_code",
      code:,
      redirect_uri: application.redirect_uri,
      client_id: application.uid,
      client_secret: application.plaintext_secret,
    }
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def refresh(refresh_token)
    post "/api/v4/oauth/token", params: {
      grant_type: "refresh_token",
      refresh_token:,
      client_id: application.uid,
      client_secret: application.plaintext_secret,
    }
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def revoke(token)
    post "/api/v4/oauth/revoke", params: { token:, client_id: application.uid, client_secret: application.plaintext_secret }
    expect(response).to have_http_status(:ok)
  end

  describe "authorizing an app" do
    before { sign_in_as(user) }

    it "logs one activity for an authorization code" do
      expect { authorize_with_code }.to change(token_activities, :count).by(1)

      activity = token_activities.sole
      expect(activity).to have_attributes(
        key: "api_token.authorized",
        owner: user,
        recipient: user,
        trackable: ApiToken.sole,
        event_id: nil,
      )
      expect(activity.parameters).to eq("application_name" => "Acme Bot", "scopes" => ["read", "write"])
    end

    it "logs one activity for a device code" do
      device_grant = Doorkeeper::DeviceAuthorizationGrant::DeviceGrant.create!(
        application:, resource_owner_id: user.id, expires_in: 300, scopes: "read",
      )

      expect {
        post "/api/v4/oauth/token", params: {
          grant_type: "urn:ietf:params:oauth:grant-type:device_code",
          device_code: device_grant.plaintext_device_code,
          client_id: application.uid,
          client_secret: application.plaintext_secret,
        }
      }.to change(token_activities.where(key: "api_token.authorized"), :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(token_activities.sole).to have_attributes(owner: user, recipient: user, trackable: ApiToken.sole)
    end

    it "still issues the token when the activity can't be logged" do
      allow_any_instance_of(ApiToken).to receive(:create_authorized_activity).and_raise(ActiveRecord::RecordNotFound)

      tokens = authorize_with_code

      expect(tokens).to include("access_token")
      expect(token_activities).to be_empty
    end

    it "doesn't log refreshes" do
      tokens = authorize_with_code

      expect {
        3.times { tokens = refresh(tokens.fetch("refresh_token")) }
      }.not_to change(PublicActivity::Activity, :count)

      expect(ApiToken.count).to eq(4)
      expect(token_activities.pluck(:key)).to eq(["api_token.authorized"])
    end

    it "never stores the token" do
      tokens = authorize_with_code
      refresh(tokens.fetch("refresh_token"))

      stored = token_activities.map { |activity| activity.parameters.to_json }.join
      ApiToken.find_each do |token|
        expect(stored).not_to include(token.token)
        expect(stored).not_to include(token.refresh_token)
      end
    end

    it "keeps the activity out of org feeds" do
      event = create(:event)
      create(:organizer_position, event:, user:)

      authorize_with_code

      expect(token_activities.sole.event_id).to be_nil
      expect(PublicActivity::Activity.for_event(event).where(trackable_type: "ApiToken")).to be_empty
      expect(PublicActivity::Activity.for_user(user)).to include(token_activities.sole)
    end
  end

  it "doesn't log client credentials grants" do
    expect {
      # These tokens have no user. HCB can't store them (`user_id` is NOT
      # NULL), so the request fails before a token exists to log.
      post "/api/v4/oauth/token", params: { grant_type: "client_credentials", scope: "read", client_id: application.uid, client_secret: application.plaintext_secret }
    }.not_to change(token_activities, :count)
  end

  describe "an app signing out" do
    let!(:token) { create(:api_token, user:, application:, scopes: "read", use_refresh_token: true) }

    it "logs one activity when the app revokes its token" do
      expect { revoke(token.plaintext_token) }.to change(token_activities, :count).by(1)

      expect(token_activities.sole).to have_attributes(
        key: "api_token.signed_out",
        owner: user,
        recipient: user,
        trackable_id: token.id,
        parameters: { "application_name" => "Acme Bot" },
      )
    end

    it "doesn't log a token that was already revoked" do
      revoke(token.plaintext_token)

      expect { revoke(token.plaintext_refresh_token) }.not_to change(PublicActivity::Activity, :count)
    end

    it "logs one activity when the app revokes its refresh token" do
      expect { revoke(token.plaintext_refresh_token) }.to change(token_activities, :count).by(1)

      expect(token_activities.sole).to have_attributes(key: "api_token.signed_out", trackable_id: token.id)
      expect(token.reload).to be_revoked
    end

    it "lets an app without a secret, like HCB Mobile, sign out with only its client ID" do
      application.update!(confidential: false)

      post "/api/v4/oauth/revoke", params: { token: token.plaintext_refresh_token }
      expect(token.reload).not_to be_revoked

      post "/api/v4/oauth/revoke", params: { token: token.plaintext_refresh_token, client_id: application.uid }
      expect(token.reload).to be_revoked
      expect(token_activities.sole).to have_attributes(key: "api_token.signed_out", trackable_id: token.id)
    end

    it "doesn't log a revoke for a token it doesn't know" do
      expect { revoke("not-a-real-token") }.not_to change(PublicActivity::Activity, :count)
    end
  end

  it "doesn't log account locks" do
    create_list(:api_token, 2, user:, application:)

    expect { user.lock! }.not_to change(token_activities, :count)
  end
end
