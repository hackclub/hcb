# frozen_string_literal: true

require "rails_helper"

# The MCP tools over the agents database, called the way a client calls them.
RSpec.describe AgentDb::Tools, :agent_db do
  agent_tables SpecOrganizationsTable

  let!(:org) { authz_org }

  before { AgentDb::Refresher.new(SpecOrganizationsTable).rebuild! }

  def call_tool(user, name, **arguments)
    server = MCP::Server.new(name: "hcb", tools: described_class::ALL, server_context: { hcb: McpService::Context.new(user:, token: nil) })
    response = JSON.parse(server.handle_json({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } }.to_json))
    result = response.fetch("result")

    [result["isError"] ? result.dig("content", 0, "text") : result.fetch("structuredContent"), result["isError"]]
  end

  it "describes the tables a tier can read, and what's hidden from it" do
    tables, = call_tool(authz_user(:auditor, org), "describe_data")
    expect(tables["tables"].map { it["name"] }).to eq(["spec_organizations"])

    detail, = call_tool(authz_user(:auditor, org), "describe_data", table: "spec_organizations")
    expect(detail["columns"].map { it["name"] }).to include("name", "for_staff", "row_refreshed_at")
    expect(detail["hidden_from_you"].map { it["name"] }).to contain_exactly("for_managers", "for_admins", "address")
    expect(detail["freshness"]).to include("stale" => false)
  end

  it "runs a query, says how fresh the answer is, and keeps a record of the call" do
    admin = authz_user(:admin, org)
    result, = call_tool(admin, "query_data", sql: "SELECT id, url FROM spec_organizations WHERE id = '#{org.public_id}'", goal: "Check one organization")

    expect(result).to include("columns" => %w[id url], "rows" => [[org.public_id, "https://hcb.test/#{org.slug}"]], "truncated" => false)
    expect(result["freshness"]["spec_organizations"]).to include("stale" => false)

    logged = AgentDb::Connection.loader { |db| db.select_one("SELECT * FROM meta.query_log ORDER BY id DESC LIMIT 1") }
    expect(logged).to include("user_id" => admin.id, "tier" => "admin", "tool" => "query_data", "goal" => "Check one organization", "row_count" => 1, "error" => nil)
  end

  it "hands a bad query's error back for the agent to fix" do
    message, error = call_tool(authz_user(:admin, org), "query_data", sql: "SELECT * FROM events", goal: "x")

    expect(error).to be(true)
    expect(message).to include("here it's organizations")
  end

  it "re-reads records from HCB on request" do
    org.update_columns(name: "Just changed")
    result, = call_tool(authz_user(:admin, org), "refresh_record", table: "spec_organizations", ids: [org.public_id, "org_missing"])

    expect(result["rows"].first).to include("Just changed")
    expect(result["not_found"]).to eq(["org_missing"])
  end

  it "answers only staff for now, and not staff who are pretending" do
    %i[manager admin_pretending outsider].each do |persona|
      message, error = call_tool(authz_user(persona, org), "query_data", sql: "SELECT 1", goal: "x")

      expect(error).to be(true), "as #{persona}"
      expect(message).to include("only available to HCB staff")
    end
  end
end
