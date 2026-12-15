# frozen_string_literal: true

module HcbMcp
  # Builds the MCP server for one request. Built per request (the Rails
  # controller pattern from the `mcp` gem) so each request carries its own
  # authenticated context; the transport runs stateless, so any Puma worker
  # can answer any request.
  module Server
    VERSION = "1.0.0"

    TOOLS = [
      Tools::Whoami,
      Tools::ListOrganizations,
      Tools::ListTransactionsMissingReceipts,
      Tools::ListTransactions,
      Tools::GetTransaction,
      Tools::ListReceipts,
      Tools::PrepareReceiptUpload,
      Tools::AddReceiptToTransaction,
      Tools::AddReceiptToReceiptBin,
    ].freeze

    # Distilled from dev-docs/for-agents/receipt-upload.md.
    INSTRUCTIONS = <<~MD
      HCB is Hack Club's financial platform. Organizations spend through HCB cards and transfers, and each expense needs a receipt. These tools let you find transactions missing receipts and upload receipts for the signed-in user. You can't move money, edit transactions, or delete receipts.

      Receipt workflow:
      1. Call whoami to confirm the account.
      2. Call list_transactions_missing_receipts (the user's own card charges by default; pass organization_id for a whole organization).
      3. Read each receipt file yourself (amount, date, merchant). HCB doesn't tell you what's on a receipt.
      4. Match each file to a transaction. Require an exact amount match (compare |amount_cents| with the receipt total, including tax and tip) plus at least one of: a date within a day or two of card_charge.spent_at, the merchant (compare with card_charge.merchant.smart_name), or the card's last4. Restaurant charges can be higher than the printed total by a tip. For foreign purchases, compare with merchant_amount_cents in merchant_currency. When card_charge.wallet is set, a different last4 on the receipt is expected.
      5. Before attaching, call list_receipts with the transaction_id to avoid duplicates.
      6. Upload: call prepare_receipt_upload, PUT the file to its upload_url (curl -T), then call add_receipt_to_transaction with the upload_id. If you can't run HTTP requests, pass file_base64 instead (3 MB max).

      Rules:
      - If more than one transaction could match, or none matches confidently, don't guess: tell the user which files you couldn't match. Attaching a receipt to the wrong transaction is worse than leaving it unattached.
      - Only use add_receipt_to_receipt_bin when the user asks you to.
      - Keep track of what you've uploaded (receipt ID, transaction ID, file) and summarize it for the user at the end.
    MD

    def self.build(context)
      base_url = HcbMcp.base_url

      MCP::Server.new(
        name: HcbMcp::SERVER_NAME,
        title: HcbMcp::SERVER_TITLE,
        version: VERSION,
        description: "Find HCB transactions missing receipts and upload receipts to them.",
        website_url: "#{base_url}/my/settings/integrations",
        icons: [{ src: "#{base_url}/brand/hcb-icon-icon-original.png", mime_type: "image/png", sizes: ["512x512"] }],
        instructions: INSTRUCTIONS,
        tools: TOOLS,
        server_context: { hcb: context },
        configuration: MCP::Configuration.new(
          # The SDK's context holds the raw request, which may carry a base64 file: leave it out.
          exception_reporter: ->(exception, _context) { Rails.error.report(exception, context: { mcp_user_id: context.user&.id }) },
          validate_tool_call_results: Rails.env.local?,
        ),
      )
    end

  end
end
