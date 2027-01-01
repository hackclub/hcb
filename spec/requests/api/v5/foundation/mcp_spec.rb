# frozen_string_literal: true

require "rails_helper"

# The MCP server, as an AI app sees it.
RSpec.describe "v5 over MCP", type: :request do
  let_it_be(:event) { create(:event, is_public: false) }
  let_it_be(:user) { create(:user) }
  let_it_be(:tag) { create(:tag, event:, label: "Travel") }
  before_all { create(:organizer_position, user:, event:, role: :manager) }

  let(:token) { v5_token(user, scopes: "tags:write uploads:write transfers:write", mcp: true) }

  def call(name, token: self.token, **arguments)
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } }.to_json,
                 headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{token}" }
    response.parsed_body.fetch("result").fetch("structuredContent").deep_symbolize_keys
  end

  it "has five tools" do
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
                 headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{token}" }
    expect(response.parsed_body["result"]["tools"].pluck("name")).to eq(%w[hcb_api_search hcb_api_details hcb_api_read hcb_api_write hcb_upload_file])
  end

  it "finds, explains, reads and writes" do
    found = call("hcb_api_search", query: "make a new tag")
    expect(found[:operations].first).to include(operation_id: "tags.create", tool: "hcb_api_write")
    expect(call("hcb_api_details", operation_id: "tags.create")).to include(body: include(:properties), scope: "tags:write")

    expect(call("hcb_api_read", operation_id: "tags.list", fields: ["label"])).to eq(data: [{ id: tag.public_id, label: "Travel" }], has_more: false, next_cursor: nil)
    made = call("hcb_api_write", operation_id: "tags.create", body: { organization_id: event.public_id, label: "New", color: "red", emoji: "🚆" })
    expect(Tag.find_by_public_id(made[:id]).label).to eq("New")
  end

  it "only finds what the token can use" do
    expect(call("hcb_api_search", query: "tags", token: v5_token(user, scopes: "tags:read", mcp: true))[:operations].pluck(:operation_id)).to match_array(%w[tags.list tags.retrieve])
  end

  it "says what's wrong in the API's words" do
    expect(call("hcb_api_read", operation_id: "nope.list").dig(:error, :code)).to eq("unknown_operation")
    expect(call("hcb_api_read", operation_id: "tags.create").dig(:error, :code)).to eq("wrong_tool")
    expect(call("hcb_api_write", operation_id: "tags.list").dig(:error, :code)).to eq("wrong_tool")
    expect(call("hcb_api_read", operation_id: "tags.retrieve").dig(:error, :code)).to eq("missing_path_param")
    expect(call("hcb_api_write", operation_id: "uploads.create").dig(:error, :code)).to eq("unknown_operation")
    expect(call("hcb_api_details", operation_id: "uploads.create")).to include(available: false, reason: a_kind_of(String))
    expect(call("hcb_api_read", operation_id: "tags.retrieve", path_params: { id: "tag_nope" }).dig(:error, :code)).to eq("not_found")
    stub_const("Api::V5::Mcp::Dispatcher::MAX_RESULT", 200)
    expect(call("hcb_api_read", operation_id: "tags.retrieve", path_params: { id: tag.public_id }).dig(:error, :code)).to eq("result_too_large")
  end

  it "can't climb out of the path with an ID" do
    expect(call("hcb_api_read", operation_id: "tags.retrieve", path_params: { id: "../token" }).dig(:error, :code)).to eq("not_found")
    expect(call("hcb_api_read", operation_id: "tags.retrieve", path_params: { id: "x?expand=organization" }).dig(:error, :code)).to eq("not_found")
  end

  it "asks the user on a page, which doesn't run anything itself" do
    body = { organization_id: event.public_id, name: "rent", amount_cents: 12_00 }
    asked = call("hcb_api_write", operation_id: "fixtures.pay", body:)
    confirmation = asked.dig(:error, :confirmation)
    expect(asked.dig(:error, :code)).to eq("confirmation_required")

    get confirmation[:url]
    expect(response).not_to have_http_status(:ok)

    authz_sign_in(create(:user))
    get confirmation[:url]
    expect(response).to have_http_status(:not_found)

    authz_sign_in(user)
    get confirmation[:url]
    expect(response.body).to include("Pay rent", "1200", event.name)
    post "#{URI(confirmation[:url]).path}/approve"
    expect(ApiV5Fixture.count).to eq(0)
    post "#{URI(confirmation[:url]).path}/deny"
    expect(ApiConfirmation.last).to be_approved

    expect(call("hcb_api_write", operation_id: "fixtures.pay", body:, confirmation_id: confirmation[:id])).to include(object: "fixture")
    expect(call("hcb_api_write", operation_id: "fixtures.pay", body:, confirmation_id: confirmation[:id])).to include(object: "fixture")
    expect(ApiV5Fixture.count).to eq(1)
  end

  it "uploads files three ways" do
    small = call("hcb_upload_file", filename: "a.txt", content_type: "text/plain", data: Base64.strict_encode64("hello"))
    expect(small).to include(object: "upload", status: "ready")
    expect(call("hcb_upload_file", filename: "a.txt", content_type: "text/plain", byte_size: 5)).to include(:upload_url, status: "waiting_for_file")

    allow(McpService::ReceiptDownload).to receive(:open).and_yield({ io: StringIO.new("hi"), filename: "b.txt", content_type: "text/plain" })
    expect(call("hcb_upload_file", filename: "b.txt", content_type: "text/plain", url: "https://example.com/b.txt")).to include(status: "ready", filename: "b.txt")
    expect(call("hcb_upload_file", filename: "b.txt", content_type: "text/plain", byte_size: 5, token: v5_token(user, scopes: "tags:read", mcp: true)).dig(:error, :code)).to eq("insufficient_scope")
  end

  it "can be turned off, and refuses tokens that aren't for it" do
    http = v5_token(user, scopes: "tags:read", mcp: false)
    post "/mcp", params: "{}", headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{http}" }
    expect(response).to have_http_status(:unauthorized)

    Flipper.disable(:mcp_v5_enabled)
    post "/mcp", params: "{}", headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{token}" }
    expect(response).to have_http_status(:service_unavailable)
  end
end
