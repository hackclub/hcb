# frozen_string_literal: true

module HcbMcp
  module Tools
    class PrepareReceiptUpload < BaseTool
      tool_name "prepare_receipt_upload"
      title "Prepare receipt upload"
      description <<~DESC.squish
        The preferred way to send a receipt file to HCB. Returns a one-time upload URL (valid 15 minutes);
        send the raw file to it with an HTTP PUT, e.g. `curl -sS -T receipt.pdf "<upload_url>"`. The response
        includes an upload_id to pass to add_receipt_to_transaction or add_receipt_to_receipt_bin.
        Receipts can be images, PDFs, or CSVs up to 50 MB. If you can't make HTTP requests, pass the file
        as file_base64 to those tools instead (3 MB max).
      DESC
      requires_scope "receipts:create"
      annotations(**Schemas::UPLOAD, title: "Prepare receipt upload")
      input_schema(
        properties: { filename: { type: "string", description: "The file's name, e.g. costco-2026-06-02.pdf." } },
        required: ["filename"],
      )
      output_schema(
        type: "object",
        properties: {
          upload_url: { type: "string" },
          method: { type: "string" },
          expires_at: { type: "string" },
          curl_example: { type: "string" },
          next_step: { type: "string" },
        },
        required: %w[upload_url method expires_at curl_example next_step],
      )

      def call
        url = ReceiptUpload.upload_url(context, filename: arguments[:filename])

        {
          upload_url: url,
          method: "PUT",
          expires_at: ReceiptUpload::LINK_EXPIRY.from_now.utc.iso8601,
          curl_example: %(curl -sS -T #{Shellwords.escape(arguments[:filename].to_s)} "#{url}"),
          next_step: "PUT the raw file bytes to upload_url (no auth header needed), then pass the upload_id from its JSON response to add_receipt_to_transaction.",
        }
      end

    end
  end
end
