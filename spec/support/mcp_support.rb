# frozen_string_literal: true

# Talking to the HCB MCP server (/mcp) from request specs.
module McpSupport
  MODERN_VERSION = "2026-07-28"
  LEGACY_VERSION = "2025-11-25"

  def create_mcp_application(**attributes)
    Doorkeeper::Application.create!(
      name: "Claude",
      redirect_uri: "https://claude.ai/api/mcp/auth_callback",
      scopes: HcbMcp::SCOPES.join(" "),
      confidential: false,
      mcp_client: true,
      registration_type: "dcr",
      **attributes,
    )
  end

  def create_mcp_token(user:, application: create_mcp_application, scopes: HcbMcp::SCOPES.join(" "))
    create(:api_token, user:, application:, scopes:, expires_in: 2.hours, use_refresh_token: true)
  end

  def enable_mcp(user)
    Flipper.enable_actor(HcbMcp::FLAG, user)
  end

  # A request on the 2026-07-28 stateless lifecycle; returns the JSON-RPC message.
  def mcp_request(method, params = {}, token: nil, version: MODERN_VERSION, id: 1)
    headers = {
      "Content-Type"         => "application/json",
      "Accept"               => "application/json, text/event-stream",
      "MCP-Protocol-Version" => version,
      "Mcp-Method"           => method,
    }
    headers["Mcp-Name"] = params[:name] if params[:name]
    headers["Authorization"] = "Bearer #{token}" if token

    if version == MODERN_VERSION
      params = params.merge(
        _meta: {
          "io.modelcontextprotocol/protocolVersion"    => MODERN_VERSION,
          "io.modelcontextprotocol/clientInfo"         => { name: "rspec", version: "1.0.0" },
          "io.modelcontextprotocol/clientCapabilities" => {},
        },
      )
    end

    post "/mcp", params: { jsonrpc: "2.0", id:, method:, params: }.to_json, headers: headers
    mcp_message
  end

  def mcp_call_tool(name, arguments = {}, token:)
    message = mcp_request("tools/call", { name:, arguments: }, token:)
    expect(message).to include("result"), message.inspect
    message["result"]
  end

  # The JSON-RPC message in the response, whether sent as JSON or as an SSE event.
  def mcp_message
    return nil if response.body.blank?
    return response.parsed_body if response.media_type == "application/json"

    data = response.body.lines.filter_map { |line| line.delete_prefix("data:").strip if line.start_with?("data:") }
    data.map { |json| JSON.parse(json) }.find { |message| message.key?("result") || message.key?("error") }
  end
end

RSpec.configure do |config|
  config.include McpSupport, type: :request
  config.before(type: :request) { host! HcbMcp.host }
end
