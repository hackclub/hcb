# frozen_string_literal: true

module McpService
  module Tools
    class UploadReceipt < Base
      tool_name "upload_receipt"
      title "Upload receipt"
      description <<~DESCRIPTION.squish
        Uploads a receipt (an image, PDF, or CSV) in two steps. This returns an upload_url that works for
        #{ReceiptUpload::EXPIRES_IN.in_minutes.to_i} minutes; POST the file to it as multipart/form-data in a field named "file",
        like curl -F "file=@receipt.pdf" "<upload_url>". With a transaction_id the receipt is attached to that transaction;
        without one it goes to your Receipt Bin,
        where HCB will try to match it to a transaction automatically.
      DESCRIPTION
      input_schema(
        properties: {
          transaction_id: { type: "string", description: "The transaction (lit_...) to attach the receipt to. txn_... IDs still work but are deprecated. Leave out to send it to your Receipt Bin." }
        }
      )
      # Making a URL changes nothing; the upload itself happens outside the MCP server.
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, transaction_id: nil)
          hcb_code = nil
          item = nil
          if transaction_id.present?
            hcb_code = find_transaction!(transaction_id)
            item = hcb_code.ledger_item
            raise ActiveRecord::RecordNotFound if item.nil?

            ReceiptUpload.authorize!(context, item)
          end

          upload = ReceiptUpload.url(context, item)

          {
            upload_url: upload[:url],
            expires_at: upload[:expires_at],
            attaches_to: hcb_code ? { transaction_id: item.public_id, url: Serializer.url_helpers.hcb_code_url(hcb_code) } : "receipt_bin"
          }
        end

      end

    end
  end
end
