# frozen_string_literal: true

module HcbMcp
  module Tools
    class GetTransaction < BaseTool
      tool_name "get_transaction"
      title "Get transaction"
      description "Gets one transaction by ID (txn_…): amount, dates, merchant, card last4, memo, and whether it still needs a receipt. Use it to double-check a match before attaching a receipt."
      requires_scope "ledgers:read"
      annotations(**Schemas::READ_ONLY, title: "Get transaction")
      input_schema(
        properties: { transaction_id: { type: "string", description: "Transaction ID (txn_…)." } },
        required: ["transaction_id"],
      )
      output_schema(Schemas::TRANSACTION)

      def call
        hcb_code = find_transaction(arguments[:transaction_id])
        raise ActiveRecord::RecordNotFound if hcb_code.ledger_item.nil?

        Serializer.transaction(hcb_code.ledger_item)
      end

    end
  end
end
