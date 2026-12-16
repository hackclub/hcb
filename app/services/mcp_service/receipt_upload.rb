# frozen_string_literal: true

module McpService
  # The short-lived URLs MCP clients upload receipt files to
  # (McpReceiptsController), handed out by get_transaction and upload_receipt.
  # A file is far too big for a model to pass along as a tool argument, so the
  # model hands the URL to something that can send files instead, like curl.
  #
  # Each URL is signed for the MCP token it was made for and for one
  # transaction's ledger item, or for the Receipt Bin. It stops working when
  # it expires or the token does, and the upload is authorized again when the
  # file arrives.
  module ReceiptUpload
    EXPIRES_IN = 15.minutes
    PURPOSE = :mcp_receipt_upload

    module_function

    # `ledger_item` is nil for the Receipt Bin.
    def url(context, ledger_item)
      expires_at = EXPIRES_IN.from_now
      token = verifier.generate(
        { "api_token_id" => context.token.id, "ledger_item_id" => ledger_item&.id },
        expires_at:,
        purpose: PURPOSE
      )

      { url: Serializer.url_helpers.mcp_receipts_url(token:), expires_at: expires_at.iso8601 }
    end

    # The API token and ledger item (nil for the Receipt Bin) a URL's token was
    # made for, or nil if it's invalid or has expired.
    def verify(token)
      payload = verifier.verified(token.to_s, purpose: PURPOSE)
      return if payload.nil?

      api_token = ApiToken.find_by(id: payload["api_token_id"])
      ledger_item = Ledger::Item.find_by(id: payload["ledger_item_id"]) if payload["ledger_item_id"]
      return if api_token.nil? || (payload["ledger_item_id"] && ledger_item.nil?)

      { api_token:, ledger_item: }
    end

    # A reimbursement payout's receipts belong on the expenses it pays out, so
    # it takes none of its own (see Ledger::Item#receipts).
    def allowed?(context, ledger_item)
      ledger_item.accepts_receipts? && ReceiptablePolicy.new(context.pundit_user, ledger_item).upload?
    end

    def verifier
      Rails.application.message_verifier(PURPOSE)
    end

  end
end
