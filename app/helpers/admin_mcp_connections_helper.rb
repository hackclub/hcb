# frozen_string_literal: true

# Links that open an AI app with this server already filled in, so connecting
# an agent is a click and a sign-in rather than copying an address around.
module AdminMcpConnectionsHelper
  ADMIN_MCP_CLIENT_NAME = "hcb-admin"

  # Claude's "add custom connector" window, on the web and in its desktop app.
  def admin_mcp_claude_link
    "https://claude.ai/customize/connectors?modal=add-custom-connector&connectorName=#{ERB::Util.url_encode("HCB Admin")}&connectorUrl=#{ERB::Util.url_encode(admin_mcp_url)}"
  end

  # Cursor takes the server as Base64 of the entry it would write to mcp.json.
  def admin_mcp_cursor_link
    config = Base64.strict_encode64({ url: admin_mcp_url }.to_json)
    "cursor://anysphere.cursor-deeplink/mcp/install?name=#{ADMIN_MCP_CLIENT_NAME}&config=#{ERB::Util.url_encode(config)}"
  end

  # VS Code takes it as JSON.
  def admin_mcp_vscode_link
    "vscode:mcp/install?#{ERB::Util.url_encode({ name: ADMIN_MCP_CLIENT_NAME, type: "http", url: admin_mcp_url }.to_json)}"
  end

  def admin_mcp_claude_code_command
    "claude mcp add -s user --transport http #{ADMIN_MCP_CLIENT_NAME} #{admin_mcp_url} && claude mcp login #{ADMIN_MCP_CLIENT_NAME}"
  end
end
