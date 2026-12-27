# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::StripeTerminalController do
  describe "#connection_token" do
    let_it_be(:user) { create(:user) }

    before do
      allow(Stripe::Terminal::ConnectionToken).to receive(:create)
        .and_return(Stripe::Terminal::ConnectionToken.construct_from(object: "terminal.connection_token", secret: "pst_test_stub"))
    end

    def authenticate_with(token)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
    end

    it "issues a connection token to a trusted OAuth app" do
      trusted_app = Doorkeeper::Application.create!(name: "Trusted App", redirect_uri: "https://hcb.hackclub.com", trusted: true, owner: user)
      authenticate_with(create(:api_token, user:, application: trusted_app))

      get :connection_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("terminal_connection_token", "secret")).to eq("pst_test_stub")
      expect(Stripe::Terminal::ConnectionToken).to have_received(:create).once
    end

    it "refuses an untrusted OAuth app" do
      untrusted_app = Doorkeeper::Application.create!(name: "Third Party App", redirect_uri: "https://example.com", trusted: false, owner: user)
      authenticate_with(create(:api_token, user:, application: untrusted_app))

      get :connection_token, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
      expect(Stripe::Terminal::ConnectionToken).not_to have_received(:create)
    end

    it "refuses a token with no OAuth app" do
      authenticate_with(create(:api_token, user:))

      get :connection_token, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(Stripe::Terminal::ConnectionToken).not_to have_received(:create)
    end
  end
end
