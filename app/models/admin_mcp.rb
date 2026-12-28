# frozen_string_literal: true

# The admin MCP server: SQL as the whole interface between an admin's agent and
# HCB. See docs/admin_mcp_log.md for how it works and why.
module AdminMcp
  SCOPE = "admin_mcp"

  def self.table_name_prefix = "admin_mcp_"
end
