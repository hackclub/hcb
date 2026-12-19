# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP CORS", type: :request do
  let(:origin) { "https://inspector.example" }

  def preflight(path, method)
    options path, headers: {
      "Origin"                         => origin,
      "Access-Control-Request-Method"  => method,
      "Access-Control-Request-Headers" => "authorization, content-type, mcp-protocol-version"
    }
  end

  it "lets browser-based MCP clients call /mcp from any origin" do
    preflight "/mcp", "POST"

    expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
    expect(response.headers["Access-Control-Allow-Methods"]).to include("POST")
    expect(response.headers["Access-Control-Allow-Headers"]).to include("authorization", "mcp-protocol-version")
  end

  it "lets them read WWW-Authenticate, which points them at sign-in" do
    post "/mcp", headers: { "Origin" => origin, "Content-Type" => "application/json" }

    expect(response).to have_http_status(:unauthorized)
    expect(response.headers["WWW-Authenticate"]).to include("resource_metadata=")
    expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
    expect(response.headers["Access-Control-Expose-Headers"]).to include("WWW-Authenticate")
  end

  it "covers the OAuth endpoints MCP clients sign in through" do
    {
      "/.well-known/oauth-protected-resource/mcp" => "GET",
      "/.well-known/oauth-protected-resource"     => "GET",
      "/.well-known/oauth-authorization-server"   => "GET",
      "/mcp/oauth/register"                       => "POST",
      "/api/v4/oauth/token"                       => "POST",
      "/api/v4/oauth/revoke"                      => "POST",
    }.each do |path, method|
      preflight path, method

      expect(response.headers["Access-Control-Allow-Origin"]).to eq("*"), path
    end
  end

  it "never allows credentials" do
    preflight "/mcp", "POST"

    expect(response.headers["Access-Control-Allow-Credentials"]).to be_nil
  end
end
