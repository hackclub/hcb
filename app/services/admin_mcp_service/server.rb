# frozen_string_literal: true

module AdminMcpService
  # HCB's separate Admin MCP server (/admin/mcp). A fresh server is built per
  # request so tools are conditionally exposed based on the token's granted scopes.
  module Server
    READ_TOOLS = [
      Tools::RunBlazerQuery
    ].freeze

    INSTRUCTIONS = <<~TEXT.squish
      HCB Admin MCP runs read-only PostgreSQL queries for staff, audited in Blazer::Audit under your account.
      Always include a LIMIT when querying large tables, and avoid SELECT * on wide tables.
      Check information_schema.tables and information_schema.columns instead of assuming table or column names.
      Key HCB schema conventions: organizations live in `events` (memberships in `organizer_positions`);
      prefer `ledger_items` joined via `ledger_mappings` and `ledgers` over legacy `hcb_codes` /
      `canonical_event_mappings`; monetary amounts are in integer cents; filter `deleted_at IS NULL` on
      soft-deletable tables; and credential/encrypted fields are excluded.
    TEXT

    module_function

    def tools_for(user:, token:)
      tools = []
      if AdminMcpController.usable_token?(token, required_scope: AdminMcpController::READ_SCOPE) && token.user_id == user&.id
        tools.concat(READ_TOOLS)
      end
      tools
    end

    def build(user:, token:)
      MCP::Server.new(
        name: "hcb-admin",
        title: "HCB Admin",
        version: "1.0.0",
        website_url: Rails.application.routes.url_helpers.root_url,
        instructions: INSTRUCTIONS,
        tools: tools_for(user:, token:),
        server_context: { admin_user: user, admin_token: token },
        configuration: MCP::Configuration.new(
          exception_reporter: ->(exception, ctx) { Rails.error.report(exception, context: { admin_mcp: ctx }) }
        )
      )
    end

  end
end
