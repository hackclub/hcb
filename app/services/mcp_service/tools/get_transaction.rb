# frozen_string_literal: true

module McpService
  module Tools
    class GetTransaction < Base
      tool_name "get_transaction"
      title "Get transaction"
      description "Gets one transaction by its ID (lit_...): whether it has a receipt (has_receipt, missing_receipt) and the receipts attached to it."
      input_schema(
        properties: {
          transaction_id: { type: "string", description: "The transaction's ID (lit_...). txn_... IDs still work but are deprecated." }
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

          Serializer.transaction(item).merge(
            receipts: item.receipts.with_attached_file.map { |receipt| Serializer.receipt(receipt) }
          )
        end

      end

    end
  end
end
