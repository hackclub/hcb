# frozen_string_literal: true

require "rails_helper"

RSpec.describe "HCB MCP settings", type: :request do
  let(:user) { create(:user) }
  let(:application) { create_mcp_application(name: "Claude", client_uri: "https://claude.ai") }

  before do
    user_session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(user_session)
  end

  describe "Integrations" do
    it "hides the AI assistants card from users without access" do
      get "/my/settings/integrations"

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("mcp-onboarding")
    end

    it "shows setup instructions and connected assistants" do
      enable_mcp(user)
      create_mcp_token(user:, application:)

      get "/my/settings/integrations"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("mcp-onboarding", "Set up HCB for me. Fetch #{HcbMcp.setup_url} and follow it.")
      expect(response.body).to include("Claude", "/users/revoke/#{application.id}")
    end

    it "disconnects an assistant" do
      enable_mcp(user)
      token = create_mcp_token(user:, application:)

      delete "/users/revoke/#{application.id}"

      expect(token.reload).to be_revoked
    end
  end

  describe "onboarding status" do
    let(:since) { 1.minute.ago.to_f }

    before { enable_mcp(user) }

    def status
      get "/my/settings/integrations/mcp/status", params: { since: }
      expect(response).to have_http_status(:ok)
      response.parsed_body
    end

    it "starts out empty" do
      expect(status).to include("started" => false, "authorized" => false, "connected" => false, "tool_called" => false, "agent" => nil)
    end

    it "ticks off steps as the assistant connects", :aggregate_failures do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)

      HcbMcp::Onboarding.track(user, :authorize_started, application:)
      expect(status).to include("started" => true, "authorized" => false)
      expect(status["agent"]).to include("name" => "Claude")

      Doorkeeper::AccessGrant.create!(
        application:, resource_owner_id: user.id, token: SecureRandom.hex,
        expires_in: 600, redirect_uri: application.redirect_uri, scopes: HcbMcp::SCOPES.join(" "),
      )
      expect(status).to include("authorized" => true, "connected" => false)
      expect(status["agent"]).to include("name" => "Claude")

      HcbMcp::Onboarding.track(user, :connected, application:)
      HcbMcp::Onboarding.track(user, :tool_called, application:)
      expect(status).to include("connected" => true, "tool_called" => true)
    end

    it "ignores assistants that were already connected" do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)
      HcbMcp::Onboarding.track(user, :tool_called, application:)

      expect(status).to include("connected" => false, "tool_called" => false)
    end
  end

  describe "Security" do
    it "lists connected assistants with their refreshable sessions" do
      token = create_mcp_token(user:, application:)
      token.update!(created_at: 3.hours.ago, ip_address: "203.0.113.7") # access token expired, refresh token still good

      get "/my/settings/security"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Claude", "AI assistant")
      expect(response.body).not_to include("Location unavailable", "203.0.113.7")
    end
  end
end
