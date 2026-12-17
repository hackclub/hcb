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
      You can inspect tables and columns via information_schema.tables and information_schema.columns.
    TEXT

    module_function

    def build(user:, token:)
      MCP::Server.new(
        name: "hcb",
        title: "HCB",
        version: "1.0.0",
        website_url: Rails.application.routes.url_helpers.root_url,
        instructions: INSTRUCTIONS,
        tools: TOOLS,
        server_context: { hcb: Context.new(user:, token:) },
        configuration: MCP::Configuration.new(
          exception_reporter: ->(exception, context) { Rails.error.report(exception, context: { mcp: context }) }
        )
      )
    end

    def build_blazer(user:, token:)
      MCP::Server.new(
        name: "hcb-blazer",
        title: "HCB Blazer",
        version: "1.0.0",
        website_url: Rails.application.routes.url_helpers.root_url,
        instructions: BLAZER_INSTRUCTIONS,
        tools: BLAZER_TOOLS,
        server_context: { hcb: Context.new(user:, token:) },
        configuration: MCP::Configuration.new(
          exception_reporter: ->(exception, context) { Rails.error.report(exception, context: { mcp: context }) }
        )
      )
    end

  end
end
