# frozen_string_literal: true

module HcbMcp
  module Tools
    # Shared by the tools that create a receipt from an upload_id or file_base64.
    class ReceiptUploadTool < BaseTool
      FILE_PROPERTIES = {
        upload_id: { type: "string", description: "From uploading the file to prepare_receipt_upload's URL. Preferred." },
        file_base64: { type: "string", description: "The file, base64-encoded, only if you can't use prepare_receipt_upload. 3 MB max." },
        filename: { type: "string", description: "The file's name; required with file_base64." },
      }.freeze

      private

      def create_receipt!(receiptable:)
        file = ReceiptUpload.attachable!(user: current_user, **arguments.slice(:upload_id, :file_base64, :filename))

        Receipt.create!(file:, receiptable:, user: current_user, upload_method: :mcp)
      rescue ReceiptUpload::Error => e
        raise Error, e.message
      end

    end
  end
end
