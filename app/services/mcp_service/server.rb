# frozen_string_literal: true

module McpService
  # HCB's MCP server (https://modelcontextprotocol.io), served at /mcp by
  # McpController. A new server is built for each request so that the
  # tools act as the request's user.
  module Server
    TOOLS = [
      Tools::ListOrganizations,
      Tools::ListTransactions,
      Tools::ListFilterValues,
      Tools::GetTransaction,
      Tools::ListMissingReceipts,
      Tools::UploadReceipt,
      Tools::UploadReceiptFromUrl,
    ].freeze

    BLAZER_TOOLS = [
      Tools::RunBlazerQuery,
    ].freeze

    INSTRUCTIONS = <<~TEXT.squish
      HCB is Hack Club's fiscal sponsorship platform. These tools read an organization's transactions
      and upload receipts for them. Start with list_organizations to find an organization's ID.
      To filter transactions by person, tag, category or merchant, get the values from list_filter_values.
      Amounts are in cents; negative amounts are money leaving the organization.
      Transaction IDs look like txn_... and organization IDs like org_...
      To upload a receipt, get a URL from upload_receipt and POST the file to it as multipart/form-data
      in a field named "file". If you can't send files but have a link that downloads the receipt without
      signing in, give the link to upload_receipt_from_url instead; HCB downloads it.
    TEXT

    BLAZER_INSTRUCTIONS = <<~TEXT.squish
      HCB Blazer runs ad-hoc PostgreSQL queries in HCB's read-only Blazer sandbox, audited under your account.
      Always include a LIMIT when querying large tables, and avoid SELECT * on wide tables.
      Check information_schema.tables and information_schema.columns instead of assuming table or column names.
      Key HCB schema conventions: organizations are stored in `events` (memberships in `organizer_positions`);
      current transactions and receipt tracking live in `ledger_items`, joined to organizations via
      `ledger_mappings` and `ledgers` (prefer these over legacy `hcb_codes` / `canonical_event_mappings`);
      monetary amounts are in integer cents; and many integer status/role/type columns are Rails enums.
    TEXT

    module_function

    def blazer_enabled?(user:, token:)
      token.scopes.include?(McpController::BLAZER_SCOPE) &&
        user.auditor?(override_pretend: true) &&
        (token.application.nil? || token.application.uid == OauthApplication::UID)
    end

    def build(user:, token:)
      blazer = blazer_enabled?(user:, token:)
      MCP::Server.new(
        name: "hcb",
        title: "HCB",
        version: "1.0.0",
        website_url: Rails.application.routes.url_helpers.root_url,
        instructions: blazer ? "#{INSTRUCTIONS} #{BLAZER_INSTRUCTIONS}" : INSTRUCTIONS,
        tools: blazer ? TOOLS + BLAZER_TOOLS : TOOLS,
        server_context: { hcb: Context.new(user:, token:) },
        configuration: MCP::Configuration.new(
          exception_reporter: ->(exception, context) { Rails.error.report(exception, context: { mcp: context }) }
        )
      )
    end

  end
end
