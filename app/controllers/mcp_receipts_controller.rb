# frozen_string_literal: true

require "base64"
require "digest"

# Takes the receipt files MCP clients upload over HTTP:
# - POST /mcp/receipts?token=...: two-step signed URLs handed out by the
#   upload_receipt tool for clients with shell/HTTP access (curl -F "file=@...").
# - PUT /mcp/receipts/staged?token=...: out-of-band staging targets for the
#   `io.modelcontextprotocol/files` extension (claude.ai / Claude Desktop),
#   storing an unattached ActiveStorage::Blob until the retry finalizes it.
class McpReceiptsController < ActionController::API
  include PublicActivity::StoreController

  CHUNK_SIZE = 64.kilobytes

  attr_reader :current_user, :current_token

  before_action :authenticate!, only: :create
  before_action :authenticate_staged!, only: :stage
  before_action :set_paper_trail_whodunnit

  def create
    file = params[:file]
    unless file.is_a?(ActionDispatch::Http::UploadedFile)
      return render_error(:bad_request, %(Send the file as multipart/form-data in a field named "file", like curl -F "file=@receipt.pdf" "<url>".))
    end

    receipt = Receipt.create!(file:, receiptable: @ledger_item, user: current_user, upload_method: :mcp)
    hcb_code = @ledger_item&.hcb_code

    render status: :created, json: {
      receipt: McpService::Serializer.receipt(receipt),
      attached_to: hcb_code ? { transaction_id: @ledger_item.public_id, url: hcb_code_url(hcb_code) } : "receipt_bin"
    }
  rescue ActiveRecord::RecordInvalid => e
    render_error(:unprocessable_content, e.record.errors.full_messages.to_sentence)
  end

  def stage
    if Rails.cache.increment("mcp_staged_uploads:#{current_user.id}", 1, expires_in: McpService::FileUpload::STAGED_UPLOAD_WINDOW).to_i > McpService::FileUpload::STAGED_UPLOADS_PER_WINDOW
      return render_error(:too_many_requests, "You're uploading receipts too quickly. Wait a few minutes and try again.")
    end

    blob_key = @staged_upload["blob_key"]
    expected_size = @staged_upload["expected_size"].to_i

    if ActiveStorage::Blob.exists?(key: blob_key)
      return render_error(:conflict, "This upload target has already been used.")
    end

    if request.content_length.present?
      declared_length = request.content_length.to_i
      if declared_length > Receipt::MAX_FILE_SIZE
        return render_error(:content_too_large, "The file is too large (the limit is #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB).")
      end

      if declared_length != expected_size
        return render_error(:bad_request, "Uploaded file size does not match declared size.")
      end
    end

    stage_request_body(blob_key:, expected_size:)
  end

  private

  def authenticate!
    upload = McpService::ReceiptUpload.verify(params[:token])

    unless McpController.usable_token?(upload&.dig(:api_token))
      return render_error(:forbidden, "This upload URL is invalid or has expired. Get a new one from upload_receipt.")
    end

    @current_token = upload[:api_token]
    @current_user = current_token.user
    @ledger_item = upload[:ledger_item]
    current_token.touch_last_used_at

    # The user's access may have changed since the URL was made.
    McpService::ReceiptUpload.authorize!(McpService::Context.new(user: current_user, token: current_token), @ledger_item) if @ledger_item
  rescue Authz::NotAuthorized
    render_error(:forbidden, "You don't have permission to upload receipts to this transaction.")
  rescue McpService::Tools::InvalidArgument => e
    render_error(:forbidden, e.message)
  end

  def authenticate_staged!
    @staged_upload = McpService::FileUpload.verify_upload_token(params[:token])

    unless McpController.usable_token?(@staged_upload&.dig("api_token"))
      return render_error(:forbidden, "This upload target is invalid or has expired.")
    end

    @current_token = @staged_upload["api_token"]
    @current_user = current_token.user
    @ledger_item = @staged_upload["ledger_item"]
    current_token.touch_last_used_at

    McpService::ReceiptUpload.authorize!(McpService::Context.new(user: current_user, token: current_token), @ledger_item) if @ledger_item
  rescue Authz::NotAuthorized
    render_error(:forbidden, "You don't have permission to upload receipts to this transaction.")
  rescue McpService::Tools::InvalidArgument => e
    render_error(:forbidden, e.message)
  end

  def stage_request_body(blob_key:, expected_size:)
    tempfile = Tempfile.new("mcp-staged-receipt", binmode: true)
    digest = Digest::SHA256.new
    bytes_read = 0

    request.body.rewind if request.body.respond_to?(:rewind)
    while (chunk = request.body.read(CHUNK_SIZE))
      bytes_read += chunk.bytesize
      if bytes_read > Receipt::MAX_FILE_SIZE
        return render_error(:content_too_large, "The file is too large (the limit is #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB).")
      end

      if bytes_read > expected_size
        return render_error(:bad_request, "Uploaded file size exceeds declared size.")
      end

      digest.update(chunk)
      tempfile.write(chunk)
    end

    if bytes_read != expected_size
      return render_error(:bad_request, "Uploaded file size does not match declared size.")
    end

    actual_sha256 = Base64.urlsafe_encode64(digest.digest, padding: false)
    expected_digest = @staged_upload["expected_digest"]
    if expected_digest.present? && !ActiveSupport::SecurityUtils.secure_compare(actual_sha256, expected_digest)
      return render_error(:bad_request, "Uploaded file does not match declared SHA-256 digest.")
    end

    tempfile.flush
    tempfile.rewind

    sanitized_name = ActiveStorage::Filename.new(@staged_upload["expected_name"].to_s).sanitized.presence
    content_type = Marcel::MimeType.for(tempfile, name: sanitized_name, declared_type: @staged_upload["expected_mime_type"])
    tempfile.rewind
    filename = McpService::ReceiptDownload.with_extension(sanitized_name, content_type)

    blob = ActiveStorage::Blob.create_and_upload!(
      io: tempfile,
      filename:,
      content_type:,
      key: blob_key,
      identify: false,
      metadata: { "mcp_staged_upload" => true, "sha256" => actual_sha256 }
    )

    McpStagedUploadCleanupJob.set(wait_until: Time.zone.at(@staged_upload["state_expires_at"]) + 1.minute).perform_later(blob.id)

    head :created
  rescue ActiveRecord::RecordNotUnique
    render_error(:conflict, "This upload target has already been used.")
  ensure
    tempfile&.close!
  end

  def render_error(status, message)
    render json: { error: message }, status:
  end

  def info_for_paper_trail
    { api_token_id: current_token&.id }
  end

end
