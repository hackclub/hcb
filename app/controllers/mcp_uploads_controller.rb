# frozen_string_literal: true

# Where AI assistants send receipt files: the link from the
# prepare_receipt_upload tool (see McpService::ReceiptUpload). The link is
# itself the credential (signed, bound to the user, short-lived), so a plain
# `curl -T receipt.pdf <link>` works from any shell.
class McpUploadsController < ActionController::API
  wrap_parameters false

  # The body is always the raw file, never params. `curl --data-binary` labels
  # it a form, which Rails would otherwise try to parse (and log).
  def process(...)
    request.set_header("CONTENT_TYPE", "application/octet-stream")
    super
  end

  def create
    link = McpService::ReceiptUpload.read_link(request.path_parameters[:token])
    return render_error("This upload link is invalid or has expired. Call prepare_receipt_upload for a new one.", :not_found) if link.nil?

    user = User.find_by(id: link["user_id"])
    unless user && !user.locked? && McpService::ReceiptUpload.connected?(user)
      return render_error("This upload link is no longer valid.", :forbidden)
    end

    if request.content_length.to_i > Receipt::MAX_FILE_SIZE
      return render_error(McpService::ReceiptUpload.too_large_message, :content_too_large)
    end

    bytes = request.body.read(Receipt::MAX_FILE_SIZE + 1).to_s.b
    upload_id = McpService::ReceiptUpload.store!(user:, bytes:, filename: link["filename"])

    render status: :created, json: {
      upload_id:,
      filename: link["filename"],
      byte_size: bytes.bytesize,
      expires_at: McpService::ReceiptUpload::UPLOAD_ID_EXPIRY.from_now.iso8601,
      next_step: "Call upload_receipt with this upload_id."
    }
  rescue McpService::ReceiptUpload::Error => e
    render_error(e.message, :unprocessable_content)
  end

  private

  def render_error(message, status)
    render json: { error: message }, status:
  end

end
