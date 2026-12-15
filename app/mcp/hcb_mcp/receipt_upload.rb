# frozen_string_literal: true

module HcbMcp
  # Getting a receipt file from an AI assistant to HCB. Two ways:
  #
  # 1. Upload link (preferred): `prepare_receipt_upload` hands out a short-lived
  #    URL the assistant PUTs the raw file to (`curl -T receipt.pdf <url>`),
  #    which answers with an `upload_id` to attach. File bytes never pass
  #    through the model, so nothing gets mangled or eats the context window.
  # 2. Inline base64, for assistants that can't make HTTP requests (chat apps
  #    without a shell), capped at MAX_INLINE_BYTES.
  #
  # Upload links and upload IDs are both bound to the user, so one user's
  # upload can't be attached by another.
  module ReceiptUpload
    class Error < StandardError; end

    CONTENT_TYPES = /\A(image\/[\w.+-]+|application\/pdf|text\/csv)\z/
    MAX_BYTES = Receipt::MAX_FILE_SIZE
    MAX_INLINE_BYTES = 3.megabytes
    LINK_EXPIRY = 15.minutes
    UPLOAD_ID_EXPIRY = 1.hour

    def self.upload_url(context, filename:)
      token = verifier.generate(
        { "user_id" => context.user.id, "application_id" => context.application.id, "filename" => sanitize_filename(filename) },
        expires_in: LINK_EXPIRY,
        purpose: :hcb_mcp_upload,
      )

      "#{HcbMcp.base_url}/mcp/uploads/#{token}"
    end

    # The upload link's payload, or nil once it's expired or been tampered with.
    def self.read_upload_token(token)
      verifier.verified(token.to_s, purpose: :hcb_mcp_upload)
    end

    # Stores an uploaded file and returns its upload ID.
    def self.store!(user:, bytes:, filename:)
      blob = ActiveStorage::Blob.create_and_upload!(
        io: StringIO.new(bytes),
        filename: sanitize_filename(filename),
        content_type: content_type!(bytes, filename),
        identify: false,
        metadata: { "hcb_mcp_user_id" => user.id },
      )

      blob.signed_id(purpose: upload_id_purpose(user), expires_in: UPLOAD_ID_EXPIRY)
    end

    # What to hand Receipt.create!(file:) for a tool call's upload_id or file_base64.
    def self.attachable!(user:, upload_id: nil, file_base64: nil, filename: nil)
      if upload_id.present?
        ActiveStorage::Blob.find_signed(upload_id.to_s, purpose: upload_id_purpose(user)) ||
          raise(Error, "That upload_id is invalid or has expired (they last #{UPLOAD_ID_EXPIRY.inspect}). Upload the file again with prepare_receipt_upload.")
      elsif file_base64.present?
        bytes = decode_base64!(file_base64)
        raise Error, "filename is required with file_base64" if filename.blank?

        { io: StringIO.new(bytes), filename: sanitize_filename(filename), content_type: content_type!(bytes, filename) }
      else
        raise Error, "Pass upload_id (from prepare_receipt_upload) or file_base64."
      end
    end

    def self.decode_base64!(data)
      data = data.to_s.sub(/\Adata:[^,]*;base64,/, "").gsub(/\s+/, "")
      raise Error, "file_base64 is too large: send files over #{MAX_INLINE_BYTES / 1.megabyte} MB with prepare_receipt_upload instead." if data.length > (MAX_INLINE_BYTES * 4 / 3) + 4

      Base64.strict_decode64(data)
    rescue ArgumentError
      raise Error, "file_base64 isn't valid base64."
    end

    def self.content_type!(bytes, filename)
      raise Error, "The file is empty." if bytes.empty?
      raise Error, "Receipts can be at most #{MAX_BYTES / 1.megabyte} MB." if bytes.bytesize > MAX_BYTES

      content_type = Marcel::MimeType.for(StringIO.new(bytes), name: filename.to_s)
      raise Error, "Receipts must be an image, a PDF, or a CSV (this file looks like #{content_type})." unless content_type.match?(CONTENT_TYPES)

      content_type
    end

    def self.sanitize_filename(filename)
      name = File.basename(filename.to_s).gsub(/[[:cntrl:]]/, "").strip.truncate(200, omission: "")
      name.presence || "receipt"
    end

    def self.upload_id_purpose(user)
      "hcb_mcp_receipt/#{user.id}"
    end

    def self.verifier
      Rails.application.message_verifier("hcb_mcp_receipt_upload")
    end

  end
end
