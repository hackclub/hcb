# frozen_string_literal: true

module McpService
  module Tools
    # For assistants that can't send a file to one of upload_receipt's URLs
    # (claude.ai, ChatGPT) but can pass along a link to one. ChatGPT also fills
    # in `file` with a temporary download link when the user attaches a file in
    # the chat (https://developers.openai.com/apps-sdk/reference, "openai/fileParams").
    class UploadReceiptFromUrl < Base
      # Per user. Each download can hold a web thread for up to ReceiptDownload::DEADLINE seconds.
      DOWNLOADS_PER_MINUTE = 10

      tool_name "upload_receipt_from_url"
      title "Upload receipt from a link"
      description <<~DESCRIPTION.squish
        Uploads a receipt (an image, PDF, or CSV) from a link. HCB downloads the file at file_url itself, so it has to be
        a link that downloads the file without signing in, not a web page. For a file on the user's computer, use
        upload_receipt instead; never put a user's file on a file-sharing site to get a link for this.
        With a transaction_id the receipt is attached to that transaction; without one it goes to your Receipt Bin,
        where HCB will try to match it to a transaction automatically. Each call adds a new receipt.
        For a file the user attached in this chat, pass it as file instead of file_url.
      DESCRIPTION
      input_schema(
        properties: {
          file_url: { type: "string", description: "An http or https link to the file, up to #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB. Give this or file." },
          # OpenAI's file object: all four properties declared, only download_url and file_id required.
          file: {
            type: "object",
            description: "A file the user attached in the chat. Give this or file_url.",
            properties: {
              download_url: { type: "string" },
              file_id: { type: "string" },
              mime_type: { type: "string" },
              file_name: { type: "string" }
            },
            required: ["download_url", "file_id"],
            additionalProperties: false
          },
          transaction_id: { type: "string", description: "The transaction (txn_...) to attach the receipt to. Leave out to send it to your Receipt Bin." }
        }
      )
      meta("openai/fileParams" => ["file"])
      # Open world: it downloads from whatever server file_url points at.
      annotations(read_only_hint: false, destructive_hint: false, idempotent_hint: false, open_world_hint: true)

      class << self
        private

        def perform(context, file_url: nil, file: nil, transaction_id: nil)
          file_url = file[:download_url] if file_url.blank? && file.is_a?(Hash)
          raise InvalidArgument, "Give file_url, or the file the user attached as file." if file_url.blank?

          hcb_code = nil
          item = nil
          # Checked before downloading anything, so a caller who can't upload can't make HCB fetch a link either.
          if transaction_id.present?
            hcb_code = find_transaction!(transaction_id)
            item = hcb_code.ledger_item
            raise ActiveRecord::RecordNotFound if item.nil?

            ReceiptUpload.authorize!(context, item)
          end

          if Rails.cache.increment("mcp_receipt_downloads:#{context.user.id}", 1, expires_in: 1.minute).to_i > DOWNLOADS_PER_MINUTE
            raise InvalidArgument, "You're uploading receipts too quickly. Wait a minute and try again."
          end

          # file_url is filtered from the logs, so this is the record of who had HCB fetch from where.
          Rails.logger.info("MCP receipt download: user #{context.user.id}, token #{context.token.id}, host #{ReceiptDownload.parse(file_url).host}")

          receipt = ReceiptDownload.open(file_url, name: (file[:file_name] if file.is_a?(Hash))) do |download|
            Receipt.create!(file: download, receiptable: item, user: context.user, upload_method: :mcp)
          end

          {
            receipt: Serializer.receipt(receipt),
            attached_to: hcb_code ? { transaction_id: hcb_code.public_id, url: Serializer.url_helpers.hcb_code_url(hcb_code) } : "receipt_bin"
          }
        end

      end

    end
  end
end
