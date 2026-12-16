# frozen_string_literal: true

module McpService
  module Tools
    class GetTransaction < Base
      tool_name "get_transaction"
      title "Get transaction"
      description <<~DESCRIPTION.squish
        Gets one transaction by its ID (txn_...): whether it has a receipt (has_receipt, missing_receipt), the receipts attached to it,
        and, if you can upload receipts to it, a receipt_upload_url to POST one to (see upload_receipt).
      DESCRIPTION
      input_schema(
        properties: {
          transaction_id: { type: "string", description: "The transaction's ID (txn_...)." }
        },
        required: ["transaction_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, transaction_id:)
          hcb_code = find_transaction!(transaction_id)
          context.authorize!(hcb_code, :show?)

          item = hcb_code.ledger_item
          raise ActiveRecord::RecordNotFound if item.nil?

          result = Serializer.transaction(item).merge(
            receipts: item.receipts.with_attached_file.map { |receipt| Serializer.receipt(receipt) }
          )

          if ReceiptUpload.allowed?(context, item)
            upload = ReceiptUpload.url(context, item)
            result.merge!(receipt_upload_url: upload[:url], receipt_upload_expires_at: upload[:expires_at])
          end

          result
        end

      end

    end
  end
end
