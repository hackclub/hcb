# frozen_string_literal: true

module McpService
  module Tools
    class PrepareReceiptUpload < Base
      tool_name "prepare_receipt_upload"
      title "Prepare receipt upload"
      description <<~DESCRIPTION.squish
        The best way to upload a receipt if you can make HTTP requests (for example, from a shell).
        Returns a link, valid for #{ReceiptUpload::LINK_EXPIRY.inspect}, to PUT the raw file to:
        `curl -sS -T receipt.pdf "<upload_url>"`. No other authentication is needed.
        Its response has an upload_id to pass to upload_receipt.
        Receipts can be images, PDFs, or CSVs up to #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB.
      DESCRIPTION
      input_schema(
        properties: {
          filename: { type: "string", description: "The file's name, with its extension (e.g. receipt.pdf)." }
        },
        required: ["filename"]
      )
      annotations(read_only_hint: false, destructive_hint: false, idempotent_hint: false, open_world_hint: false)

      class << self
        private

        def perform(context, filename:)
          upload_url = ReceiptUpload.link_for(user: context.user, filename:)

          {
            upload_url:,
            method: "PUT",
            expires_at: ReceiptUpload::LINK_EXPIRY.from_now.iso8601,
            curl_example: %(curl -sS -T #{Shellwords.escape(filename)} "#{upload_url}"),
            next_step: "PUT the raw file to upload_url, then pass the upload_id from its response to upload_receipt."
          }
        end

      end

    end
  end
end
