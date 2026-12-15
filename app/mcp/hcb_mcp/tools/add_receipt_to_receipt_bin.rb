# frozen_string_literal: true

module HcbMcp
  module Tools
    class AddReceiptToReceiptBin < ReceiptUploadTool
      tool_name "add_receipt_to_receipt_bin"
      title "Add receipt to Receipt Bin"
      description <<~DESC.squish
        Uploads a receipt to your Receipt Bin without attaching it to a transaction; you can match it on
        HCB later. Only use this when the user asks for it. Receipts you can't confidently match should be
        reported back to the user, not put in the Receipt Bin.
      DESC
      requires_scope "receipts:create"
      annotations(**Schemas::UPLOAD, title: "Add receipt to Receipt Bin")
      input_schema(properties: FILE_PROPERTIES)
      output_schema(
        type: "object",
        properties: { receipt: Schemas::RECEIPT },
        required: ["receipt"],
      )

      def call
        { receipt: Serializer.receipt(create_receipt!(receiptable: nil)) }
      end

    end
  end
end
