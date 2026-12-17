# frozen_string_literal: true

module AdminMcpService
  # HCB's separate Admin MCP server (/admin/mcp). A fresh server is built per
  # request so tools are conditionally exposed based on the token's granted scopes.
  module Server
    READ_TOOLS = [
      Tools::SchemaOverview,
      Tools::DescribeTable,
      Tools::Sql
    ].freeze

    INSTRUCTIONS = <<~TEXT.squish
      HCB Admin MCP provides audited, read-only SQL access to HCB's PostgreSQL database for staff.
      Use a two-step workflow: call schema_overview (optionally filtered by domain or search) to find
      relevant tables, then describe_table to inspect exact columns, enums, and indexes before running sql.
      Key HCB conventions: organizations live in `events` (memberships in `organizer_positions`);
      prefer `ledger_items` joined via `ledger_mappings` and `ledgers` over legacy `hcb_codes` /
      `canonical_event_mappings`; monetary amounts are in integer cents; filter `deleted_at IS NULL` on
      soft-deletable tables; and encrypted/credential fields are excluded from SQL.
    TEXT

    module_function

    def tools_for(context)
      tools = []
      tools.concat(READ_TOOLS) if context.authorized?(AdminMcpController::READ_SCOPE)
      tools
    end

    def build(user:, token:)
      context = Context.new(user:, token:)
      MCP::Server.new(
        name: "hcb-admin",
        title: "HCB Admin",
        version: "1.0.0",
        website_url: Rails.application.routes.url_helpers.root_url,
        instructions: INSTRUCTIONS,
        tools: tools_for(context),
        server_context: { admin_hcb: context },
        configuration: MCP::Configuration.new(
          exception_reporter: ->(exception, ctx) { Rails.error.report(exception, context: { admin_mcp: ctx }) }
        )
      )
    end

  end
end
