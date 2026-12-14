# frozen_string_literal: true

module McpService
  module Tools
    class GetTransaction < Base
      tool_name "get_transaction"
      title "Get transaction"
      description "Gets one transaction by its ID (txn_...), including the receipts attached to it."
      required_scope "ledgers:read"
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

          result = Serializer.transaction(item)
          # Receipts are behind their own scope in the v4 API, so keep them there.
          if context.scope?("receipts:read")
            result[:receipts] = item.receipts.with_attached_file.map { |receipt| Serializer.receipt(receipt) }
          end
          result
        end

      end

    end
  end
end
