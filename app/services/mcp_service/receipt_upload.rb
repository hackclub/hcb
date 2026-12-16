# frozen_string_literal: true

module McpService
  # Upload links: a way to get a receipt file to HCB without passing it
  # through the model as base64, which bloats the file by a third, eats the
  # model's context, and can get garbled along the way.
  #
  # The prepare_receipt_upload tool hands out a short-lived link the assistant
  # PUTs the raw file to (`curl -T receipt.pdf <link>`, see
  # McpUploadsController). That answers with an upload_id, which upload_receipt
  # turns into a receipt. Links and upload IDs are both bound to the user, so
  # one user's upload can't be attached by another.
  module ReceiptUpload
    class Error < StandardError; end

    LINK_EXPIRY = 15.minutes
    UPLOAD_ID_EXPIRY = 1.hour

    # What Receipt accepts (see its `file` validations).
    CONTENT_TYPES = /\A(image\/[\w.+-]+|application\/pdf|text\/csv)\z/

    module_function

    def link_for(user:, filename:)
      token = verifier.generate(
        { "user_id" => user.id, "filename" => sanitize_filename(filename) },
        expires_in: LINK_EXPIRY,
        purpose: :mcp_receipt_upload
      )

      Rails.application.routes.url_helpers.mcp_upload_url(token)
    end

    # The link's contents, or nil if it's expired or been tampered with.
    def read_link(token)
      verifier.verified(token.to_s, purpose: :mcp_receipt_upload)
    end

    # Whether the user still has an assistant connected. Disconnecting revokes
    # the tokens, which should also stop links that are still out there.
    def connected?(user)
      user.api_tokens.not_revoked.any?(&:mcp?)
    end

    # Stores an uploaded file and returns its upload ID.
    def store!(user:, bytes:, filename:)
      raise Error, "The file is empty." if bytes.empty?
      raise Error, too_large_message if bytes.bytesize > Receipt::MAX_FILE_SIZE

      content_type = Marcel::MimeType.for(StringIO.new(bytes), name: filename)
      unless CONTENT_TYPES.match?(content_type)
        raise Error, "Receipts must be an image, a PDF, or a CSV, and this looks like #{content_type}."
      end

      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(bytes), filename:, content_type:, identify: false)
      PurgeUnclaimedUploadJob.set(wait: UPLOAD_ID_EXPIRY + 5.minutes).perform_later(blob)

      blob.signed_id(purpose: upload_id_purpose(user), expires_in: UPLOAD_ID_EXPIRY)
    end

    # Yields the file an upload_id refers to, to make it into a receipt. Each
    # upload can only become one receipt: the lock makes a second call with the
    # same upload_id (an assistant retrying, or calling twice at once) wait for
    # the first and then find the upload used.
    def claim!(user:, upload_id:)
      blob = ActiveStorage::Blob.find_signed(upload_id.to_s, purpose: upload_id_purpose(user))
      raise Error, "That upload_id is invalid or has expired. Upload the file again with prepare_receipt_upload." if blob.nil?

      blob.with_lock do
        raise Error, "That upload has already been used for a receipt. Upload the file again to attach it somewhere else." if blob.attachments.exists?

        yield blob
      end
    end

    def too_large_message
      "The file is too large (the limit is #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB)."
    end

    def sanitize_filename(filename)
      File.basename(filename.to_s).gsub(/[[:cntrl:]]/, "").strip.truncate(200, omission: "").presence || "receipt"
    end

    def upload_id_purpose(user)
      "mcp_receipt_upload/#{user.id}"
    end

    # URL-safe, since the token goes in the link's path.
    def verifier
      ActiveSupport::MessageVerifier.new(Rails.application.key_generator.generate_key("mcp_receipt_upload"), url_safe: true)
    end

  end
end
