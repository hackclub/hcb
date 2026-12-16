# frozen_string_literal: true

module McpService
  module Tools
    class UploadReceipt < Base
      tool_name "upload_receipt"
      title "Upload receipt"
      description <<~DESCRIPTION.squish
        Uploads a receipt (an image, PDF, or CSV) from a link. HCB downloads the file at file_url itself, so it has to be
        a public link that downloads the file, not a web page or a link that needs signing in.
        With a transaction_id the receipt is attached to that transaction; without one it goes to your Receipt Bin,
        where HCB will try to match it to a transaction automatically.
      DESCRIPTION
      input_schema(
        properties: {
          file_url: { type: "string", description: "An http or https link to the file, up to #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB." },
          transaction_id: { type: "string", description: "The transaction (txn_...) to attach the receipt to. Leave out to send it to your Receipt Bin." }
        },
        required: ["file_url"]
      )
      # Open world: it downloads from whatever server file_url points at.
      annotations(read_only_hint: false, destructive_hint: false, idempotent_hint: false, open_world_hint: true)

      class << self
        private

        def perform(context, file_url:, transaction_id: nil)
          hcb_code = nil
          item = nil
          # Checked before downloading anything, so a caller who can't upload can't make HCB fetch a link either.
          if transaction_id.present?
            hcb_code = find_transaction!(transaction_id)
            item = hcb_code.ledger_item
            raise ActiveRecord::RecordNotFound if item.nil?
            # A reimbursement payout's receipts belong on the expenses it pays out (see Ledger::Item#receipts).
            raise InvalidArgument, "This is a reimbursement payout; its receipts go on the expenses it pays out." unless item.accepts_receipts?

            context.authorize!(item, :upload?, policy_class: ReceiptablePolicy)
          end

          receipt = ReceiptDownload.open(file_url) do |file|
            Receipt.create!(file:, receiptable: item, user: context.user, upload_method: :mcp)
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
