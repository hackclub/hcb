# frozen_string_literal: true

module Mcp
  # Where AI assistants send receipt files: the URL from the
  # `prepare_receipt_upload` tool, which is itself the credential (signed,
  # bound to the user, valid for 15 minutes), so `curl -T file <url>` works
  # from any shell. Rate limited in config/initializers/rack_attack.rb.
  class UploadsController < ActionController::API
    wrap_parameters false

    # The body is always the raw file. `curl --data-binary @receipt.pdf` labels
    # it a form, which Rails would otherwise try (and fail) to parse as params.
    def process(...)
      request.set_header("CONTENT_TYPE", "application/octet-stream")
      super
    end

    def create
      payload = HcbMcp::ReceiptUpload.read_upload_token(request.path_parameters[:token])
      return render_error("This upload link is invalid or has expired. Call prepare_receipt_upload for a new one.", :not_found) if payload.nil?

      user = User.find_by(id: payload["user_id"])
      connected = user.present? && ApiToken.where(user:, application_id: payload["application_id"]).not_revoked.exists?
      return render_error("This upload link is no longer valid.", :forbidden) unless connected && !user.locked? && HcbMcp.enabled_for?(user)

      bytes = request.body.read(HcbMcp::ReceiptUpload::MAX_BYTES + 1).to_s.b
      upload_id = HcbMcp::ReceiptUpload.store!(user:, bytes:, filename: payload["filename"])

      render status: :created, json: {
        upload_id:,
        filename: payload["filename"],
        byte_size: bytes.bytesize,
        expires_at: HcbMcp::ReceiptUpload::UPLOAD_ID_EXPIRY.from_now.utc.iso8601,
        next_step: "Call add_receipt_to_transaction (or add_receipt_to_receipt_bin) with this upload_id.",
      }
    rescue HcbMcp::ReceiptUpload::Error => e
      render_error(e.message, :unprocessable_content)
    end

    private

    def render_error(message, status)
      render json: { error: message }, status:
    end

  end
end
