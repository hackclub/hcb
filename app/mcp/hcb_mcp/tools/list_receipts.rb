# frozen_string_literal: true

module HcbMcp
  module Tools
    class ListReceipts < BaseTool
      tool_name "list_receipts"
      title "List receipts"
      description <<~DESC.squish
        Lists the receipts already attached to a transaction, so you don't upload a duplicate. Without a
        transaction_id, lists the receipts in your Receipt Bin (uploaded but not yet attached to a transaction).
      DESC
      requires_scope "receipts:read"
      annotations(**Schemas::READ_ONLY, title: "List receipts")
      input_schema(
        properties: { transaction_id: { type: "string", description: "Transaction ID (txn_…). Omit to list your Receipt Bin." } },
      )
      output_schema(
        type: "object",
        properties: { receipts: { type: "array", items: Schemas::RECEIPT } },
        required: ["receipts"],
      )

      def call
        receipts =
          if arguments[:transaction_id].present?
            find_transaction(arguments[:transaction_id]).receipts
          else
            Receipt.in_receipt_bin.where(user: current_user).order(created_at: :desc).limit(100)
          end

        { receipts: receipts.with_attached_file.includes(:user).map { |receipt| Serializer.receipt(receipt) } }
      end

    end
  end
end
