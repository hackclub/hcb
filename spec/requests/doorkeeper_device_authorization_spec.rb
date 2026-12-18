# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Doorkeeper device authorization", type: :request do
  def request_device_code(application, scope:)
    post "/api/v4/oauth/authorize_device", params: { client_id: application.uid, scope: }
  end

  it "refuses the shared MCP application" do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    mcp_application = McpService::OauthApplication.find_or_create!

    expect { request_device_code(mcp_application, scope: "read write") }
      .not_to change(Doorkeeper::DeviceAuthorizationGrant::DeviceGrant, :count)
    expect(response.parsed_body["error"]).to eq("unauthorized_client")
  end

  it "refuses scopes the application doesn't have" do
    application = Doorkeeper::Application.create!(name: "CLI", redirect_uri: "https://example.com/callback", confidential: false, owner: create(:user), scopes: "read")

    expect { request_device_code(application, scope: "read write") }
      .not_to change(Doorkeeper::DeviceAuthorizationGrant::DeviceGrant, :count)
    expect(response.parsed_body["error"]).to eq("invalid_scope")
  end

  it "lets other applications ask for their own scopes" do
    application = Doorkeeper::Application.create!(name: "CLI", redirect_uri: "https://example.com/callback", confidential: false, owner: create(:user), scopes: "read")
    request = Doorkeeper::DeviceAuthorizationGrant::OAuth::DeviceAuthorizationRequest.new(
      Doorkeeper.config, Doorkeeper::OAuth::Client.new(application), "www.example.com", { scope: "read" }
    )

    expect(request).to be_valid
  end
end
