# frozen_string_literal: true

module McpService
  module Tools
    # `upload_receipt` variant for clients declaring `io.modelcontextprotocol/files`
    # (such as claude.ai and Claude Desktop). Uses the out-of-band `input_required`
    # -> PUT -> retry flow so receipt bytes never enter model context.
    class UploadReceiptFile < Base
      tool_name "upload_receipt"
      title "Upload receipt"
      description <<~DESCRIPTION.squish
        Uploads a receipt (an image, PDF, or CSV) to HCB. With a transaction_id the receipt is attached to that
        transaction; without one it goes to your Receipt Bin, where HCB will try to match it to a transaction
        automatically. Each call adds a new receipt.
      DESCRIPTION
      input_schema(
        properties: {
          file: {
            type: "object",
            "x-mcp-file": {
              accept: ["image/*", "application/pdf", "text/csv"],
              maxSize: Receipt::MAX_FILE_SIZE
            },
            description: "The receipt file to upload (an image, PDF, or CSV, up to #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB).",
            properties: {
              id: { type: "string", minLength: 1, maxLength: 128 },
              name: { type: "string" },
              mimeType: { type: "string" },
              size: { type: "integer", minimum: 0 },
              digest: {
                type: "object",
                properties: {
                  algorithm: { const: "sha-256" },
                  value: { type: "string" }
                },
                required: ["algorithm", "value"]
              },
              data: { type: "string" }
            },
            required: ["id", "mimeType", "size"]
          },
          transaction_id: {
            type: "string",
            description: "The transaction (lit_...) to attach the receipt to. txn_... IDs still work but are deprecated. Leave out to send it to your Receipt Bin."
          }
        },
        required: ["file"]
      )
      annotations(read_only_hint: false, destructive_hint: false, idempotent_hint: false, open_world_hint: false)

      class << self
        def call(server_context:, **arguments)
          result = handle_call(server_context, file: arguments[:file], transaction_id: arguments[:transaction_id])
          return result if result.is_a?(MCP::Server::InputRequiredResult)

          MCP::Tool::Response.new([{ type: "text", text: result.to_json }], structured_content: result)
        rescue ActiveRecord::RecordNotFound
          error_response("Not found. Check the ID and that you have access to it.")
        rescue Authz::NotAuthorized
          error_response("You don't have permission to do that.")
        rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved => e
          error_response(e.record&.errors&.full_messages&.to_sentence.presence || e.message)
        rescue InvalidArgument => e
          error_response(e.message)
        end

        private

        def handle_call(server_context, file:, transaction_id: nil)
          context = server_context[:hcb]

          unless server_context.request_state.nil?
            return finalize_staged_upload(context, server_context.request_state, file:, transaction_id:)
          end

          size = FileUpload.read_key(file, :size).to_i
          raise InvalidArgument, "The receipt file is empty." if size.zero?

          if file.key?(:data) || file.key?("data")
            raise InvalidArgument, "Inline file uploads are not supported; upload the file out of band."
          end

          unless FileUpload.upload_enabled?(server_context)
            raise MCP::Server::MissingRequiredClientCapabilityError.new(
              { extensions: { FileUpload::EXTENSION_ID => { upload: {} } } }
            )
          end

          if size > Receipt::MAX_FILE_SIZE
            raise InvalidArgument, "The file is too large (the limit is #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB)."
          end

          mime_type = FileUpload.read_key(file, :mimeType).to_s
          unless FileUpload.allowed_declared_mime_type?(mime_type, user: context.user)
            raise InvalidArgument, mime_type == "text/csv" ? "File cannot be a CSV." : "Unsupported receipt file type (#{mime_type}). Upload an image or PDF."
          end

          _hcb_code, item = resolve_and_authorize_transaction!(context, transaction_id)

          upload_id = SecureRandom.urlsafe_base64(24)
          target_expires_at = FileUpload::TARGET_EXPIRES_IN.from_now
          state_expires_at = FileUpload::STATE_EXPIRES_IN.from_now

          target = FileUpload.issue_target(context:, ledger_item: item, file:, upload_id:, target_expires_at:, state_expires_at:)
          request_state = { u: upload_id, uid: context.user.id, tid: context.token.id, exp: state_expires_at.to_i }.to_json

          FileUpload::UploadRequestResult.new(request_state:, uploads: [target])
        end

        def finalize_staged_upload(context, raw_state, file:, transaction_id:)
          state = parse_state(raw_state, context)
          raise invalid_request_state_error if state.nil?

          upload_id = state["u"]
          raise invalid_request_state_error if Rails.cache.exist?(FileUpload.consumed_cache_key(upload_id))

          blob = ActiveStorage::Blob.find_by(key: FileUpload.blob_key(upload_id))
          raise invalid_request_state_error if blob&.metadata&.dig("mcp_consumed")

          if blob.nil? || !blob.service.exist?(blob.key)
            raise InvalidArgument, "The uploaded receipt file was not found. Please try uploading again."
          end

          expected_size = FileUpload.read_key(file, :size).to_i
          if blob.byte_size != expected_size || blob.byte_size.zero? || blob.byte_size > Receipt::MAX_FILE_SIZE
            raise InvalidArgument, "The uploaded file did not match its expected size."
          end

          unless FileUpload.digest_matches?(blob.metadata["sha256"].to_s, FileUpload.read_key(file, :digest))
            raise InvalidArgument, "The uploaded file did not match its SHA-256 digest."
          end

          hcb_code, item = resolve_and_authorize_transaction!(context, transaction_id)

          consumed = blob.with_lock do
            blob.reload
            next false if blob.metadata["mcp_consumed"] || blob.attachments.exists?

            blob.update!(metadata: blob.metadata.merge("mcp_consumed" => true))
            true
          end
          raise invalid_request_state_error unless consumed

          remaining_ttl = [state["exp"].to_i - Time.current.to_i, 1].max
          Rails.cache.write(FileUpload.consumed_cache_key(upload_id), true, expires_in: remaining_ttl.seconds)

          begin
            receipt = Receipt.create!(file: blob, receiptable: item, user: context.user, upload_method: :mcp)
          rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved
            blob.service.delete(blob.key)
            raise
          end

          {
            receipt: Serializer.receipt(receipt),
            attached_to: hcb_code ? { transaction_id: item.public_id, url: Serializer.url_helpers.hcb_code_url(hcb_code) } : "receipt_bin"
          }
        end

        def parse_state(raw_state, context)
          parsed = JSON.parse(raw_state.to_s)
          return unless parsed.is_a?(Hash) && parsed["u"].is_a?(String)
          return unless parsed["uid"] == context.user.id && parsed["tid"] == context.token.id

          parsed
        rescue JSON::ParserError
          nil
        end

        def resolve_and_authorize_transaction!(context, transaction_id)
          return [nil, nil] if transaction_id.blank?

          hcb_code = find_transaction!(transaction_id)
          item = hcb_code.ledger_item
          raise ActiveRecord::RecordNotFound if item.nil?

          ReceiptUpload.authorize!(context, item)
          [hcb_code, item]
        end

        def invalid_request_state_error
          MCP::Server::RequestHandlerError.new(
            "Invalid or expired requestState",
            nil,
            error_type: :invalid_params,
            error_code: JsonRpcHandler::ErrorCode::INVALID_PARAMS
          )
        end

      end

    end
  end
end
