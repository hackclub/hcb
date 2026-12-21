# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::PushTokensController do
  render_views

  let(:user) { create(:user) }
  let(:token) { "ExponentPushToken[abc123]" }

  def sign_in(user, **attributes)
    request.headers["Authorization"] = "Bearer #{create(:api_token, user:, **attributes).plaintext_token}"
  end

  before { sign_in(user) }

  describe "#create" do
    it "registers the device once" do
      2.times { post(:create, params: { token: }, format: :json) }

      expect(response).to have_http_status(:created), response.body
      expect(response.parsed_body).to include("object" => "push_token", "id" => User::PushToken.sole.public_id)
      expect(response.body).not_to include("abc123")
      expect(User::PushToken.sole).to have_attributes(user:, token:)
    end

    it "moves the device to whoever signed in on it last" do
      previous = User::PushToken.create!(user: create(:user), token:)

      post(:create, params: { token: }, format: :json)

      expect(previous.reload.user).to eq(user)
    end

    it "rejects something that isn't an Expo push token" do
      post(:create, params: { token: "https://example.com" }, format: :json)

      expect(response).to have_http_status(:bad_request)
      expect(User::PushToken.count).to eq(0)
    end

    it "needs push_tokens:write with a restricted token" do
      sign_in(user, scopes: ["restricted"])
      post(:create, params: { token: }, format: :json)
      expect(response).to have_http_status(:forbidden)

      sign_in(user, scopes: ["restricted", "push_tokens:write"])
      post(:create, params: { token: }, format: :json)
      expect(response).to have_http_status(:created)
    end
  end

  describe "#destroy" do
    it "removes the user's device" do
      User::PushToken.create!(user:, token:)

      delete(:destroy, params: { token: }, format: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(User::PushToken.count).to eq(0)
    end

    it "doesn't remove someone else's device" do
      User::PushToken.create!(user: create(:user), token:)

      delete(:destroy, params: { token: }, format: :json)

      expect(response).to have_http_status(:not_found)
      expect(User::PushToken.count).to eq(1)
    end
  end
end
