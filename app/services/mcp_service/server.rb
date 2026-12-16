# frozen_string_literal: true

module McpService
  # HCB's MCP server (https://modelcontextprotocol.io), served at /mcp by
  # McpController. A new server is built for each request so that the
  # tools act as the request's user.
  module Server
    TOOLS = [
      Tools::ListOrganizations,
      Tools::ListTransactions,
      Tools::GetTransaction,
      Tools::ListMissingReceipts,
      Tools::PrepareReceiptUpload,
      Tools::UploadReceipt,
    ].freeze

    INSTRUCTIONS = <<~TEXT.squish
      HCB is Hack Club's fiscal sponsorship platform. These tools read an organization's transactions
      and upload receipts for them. Start with list_organizations to find an organization's ID.
      Amounts are in cents; negative amounts are money leaving the organization.
      Transaction IDs look like txn_... and organization IDs like org_...
      To upload a receipt, use prepare_receipt_upload if you can make HTTP requests, so the file
      doesn't have to pass through you; otherwise pass it to upload_receipt as base64.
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

  end
end
