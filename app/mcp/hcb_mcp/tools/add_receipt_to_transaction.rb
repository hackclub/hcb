# frozen_string_literal: true

module HcbMcp
  module Tools
    class AddReceiptToTransaction < ReceiptUploadTool
      tool_name "add_receipt_to_transaction"
      title "Add receipt to transaction"
      description <<~DESC.squish
        Attaches a receipt file to a transaction (txn_…). Only attach when you're confident it's the right
        transaction: the receipt total matches the amount exactly, plus the date, merchant, or card last4
        agrees. Check list_receipts first so you don't add a duplicate. Uploading the same file twice creates
        two receipts.
      DESC
      requires_scope "receipts:create"
      annotations(**Schemas::UPLOAD, title: "Add receipt to transaction")
      input_schema(
        properties: {
          transaction_id: { type: "string", description: "Transaction ID (txn_…)." },
          **FILE_PROPERTIES,
        },
        required: ["transaction_id"],
      )
      output_schema(
        type: "object",
        properties: { receipt: Schemas::RECEIPT, transaction: Schemas::TRANSACTION },
        required: %w[receipt transaction],
      )

      def call
        hcb_code = HcbCode.find_by_public_id(arguments[:transaction_id].to_s.strip) || raise(ActiveRecord::RecordNotFound)
        authorize(hcb_code, :upload?, policy_class: ReceiptablePolicy)
        raise ActiveRecord::RecordNotFound if hcb_code.ledger_item.nil?

        receipt = create_receipt!(receiptable: hcb_code.ledger_item)

        { receipt: Serializer.receipt(receipt), transaction: Serializer.transaction(hcb_code.ledger_item.reload) }
      end

    end
  end
end
