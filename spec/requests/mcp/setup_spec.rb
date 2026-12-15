# frozen_string_literal: true

require "rails_helper"

RSpec.describe "HCB MCP setup playbook", type: :request do
  it "serves instructions for assistants as Markdown" do
    Flipper.enable(HcbMcp::FLAG)

    get "/mcp/setup.md"

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/markdown")
    expect(response.body).to start_with("# Connect your AI assistant to HCB")
    expect(response.body).to include(
      "claude mcp add --transport http --scope user hcb #{HcbMcp.resource_url}",
      "https://claude.ai/customize/connectors?modal=add-custom-connector&connectorName=HCB&connectorUrl=#{ERB::Util.url_encode(HcbMcp.resource_url)}",
    )
    expect(response.body).not_to include("&amp;")
  end

  it "is hidden until the MCP server launches" do
    get "/mcp/setup.md"

    expect(response).to have_http_status(:not_found)
  end
end
