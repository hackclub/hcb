# frozen_string_literal: true

module McpService
  module Tools
    class UploadReceipt < Base
      DATA_URL_PREFIX = /\Adata:[^;,]*;base64,/

      tool_name "upload_receipt"
      title "Upload receipt"
      description <<~DESCRIPTION.squish
        Uploads a receipt (an image, PDF, or CSV): either an upload_id from sending the file to
        prepare_receipt_upload's link (best, if you can make HTTP requests), or the file itself as base64.
        With a transaction_id it's attached to that transaction; without one it goes to your Receipt Bin,
        where HCB will try to match it to a transaction automatically.
      DESCRIPTION
      input_schema(
        properties: {
          upload_id: { type: "string", description: "From uploading the file to prepare_receipt_upload's link. Use this or file_base64." },
          file_base64: { type: "string", description: "The file's contents, base64-encoded. A data: URL is also accepted. Use this or upload_id." },
          filename: { type: "string", description: "The file's name, with its extension (e.g. receipt.pdf). Required with file_base64." },
          transaction_id: { type: "string", description: "The transaction (txn_...) to attach the receipt to. Leave out to send it to your Receipt Bin." }
        }
      )
      annotations(read_only_hint: false, destructive_hint: false, idempotent_hint: false, open_world_hint: false)

      class << self
        private

        def perform(context, upload_id: nil, file_base64: nil, filename: nil, transaction_id: nil)
          hcb_code = nil
          if transaction_id.present?
            hcb_code = find_transaction!(transaction_id)
            context.authorize!(hcb_code, :upload?, policy_class: ReceiptablePolicy)
          end

          create_receipt = lambda do |file|
            Receipt.create!(file:, receiptable: hcb_code&.ledger_item, user: context.user, upload_method: :mcp)
          end

          receipt = if upload_id.present?
                      raise InvalidArgument, "Pass upload_id or file_base64, not both." if file_base64.present?

                      ReceiptUpload.claim!(user: context.user, upload_id:, &create_receipt)
                    elsif file_base64.present?
                      raise InvalidArgument, "filename is required with file_base64." if filename.blank?

                      io = StringIO.new(decode(file_base64))
                      create_receipt.call({ io:, filename:, content_type: Marcel::MimeType.for(io, name: filename) })
                    else
                      raise InvalidArgument, "Pass upload_id (from prepare_receipt_upload) or file_base64."
                    end

          {
            receipt: Serializer.receipt(receipt),
            attached_to: hcb_code ? { transaction_id: hcb_code.public_id, url: Serializer.url_helpers.hcb_code_url(hcb_code) } : "receipt_bin"
          }
        end

        def decode(file_base64)
          encoded = file_base64.sub(DATA_URL_PREFIX, "").gsub(/\s/, "")
          raise InvalidArgument, "The file is empty." if encoded.empty?
          # Check the size before decoding so a huge payload isn't held twice.
          raise InvalidArgument, "The file is too large (the limit is #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB)." if encoded.bytesize * 3 / 4 > Receipt::MAX_FILE_SIZE

          Base64.strict_decode64(encoded)
        rescue ArgumentError
          raise InvalidArgument, "file_base64 isn't valid base64."
        end

      end

    end
  end
end
