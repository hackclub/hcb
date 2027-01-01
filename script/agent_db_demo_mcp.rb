# frozen_string_literal: true

# DEMO ONLY. A local MCP server over stdin/stdout for the agents database:
# no network port, nothing reachable from outside this machine.
#
# It stands in for the admin sign-in that isn't built yet: every call runs as
# one HCB admin from the local database (AGENT_DB_DEMO_USER_ID, or the first
# active admin). The tier, the query runner and the log are the real ones.
#
#   script/agent-db-demo-mcp          (what an MCP client launches)

# MCP owns stdout. Anything Rails prints while booting goes to stderr.
protocol_out = $stdout.dup
$stdout.reopen($stderr)

ENV["RAILS_ENV"] ||= "development"
require_relative "../config/environment"
abort "The demo server only runs in development." unless Rails.env.development?
abort "AGENT_DATABASE_URL isn't set." unless AgentDb.enabled?

user = if ENV["AGENT_DB_DEMO_USER_ID"].present?
         User.find(ENV["AGENT_DB_DEMO_USER_ID"])
       else
         User.where(access_level: [:admin, :superadmin], pretend_is_not_admin: false, locked_at: nil).order(:id).first
       end
abort "No admin to run as." unless user && AgentDb.tier_for(user) == :admin

server = MCP::Server.new(
  name: "hcb-agents-demo",
  version: "0.0.1",
  instructions: "Read-only SQL over a copy of HCB's data made for agents. Call describe_data first to see the tables and columns, then query_data with one SELECT. Amounts are in cents. Every answer says how fresh each table is.",
  tools: AgentDb::Tools::ALL,
  server_context: { hcb: McpService::Context.new(user:, token: nil) }
)

$stdout = protocol_out
$stdout.sync = true
warn "hcb-agents-demo ready (tier: admin, local stand-in for sign-in)"
MCP::Server::Transports::StdioTransport.new(server).open
