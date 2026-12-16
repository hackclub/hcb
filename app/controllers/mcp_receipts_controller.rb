# frozen_string_literal: true

# Takes the receipt files MCP clients POST to the short-lived URLs that the
# upload_receipt tool hands out (see McpService::ReceiptUpload). The signed
# token in the URL stands in for the MCP bearer token, so anything that can
# send a file can upload one:
#
#   curl -F "file=@receipt.pdf" "<url>"
class McpReceiptsController < ActionController::API
  include PublicActivity::StoreController

  attr_reader :current_user, :current_token

  before_action :authenticate!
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
      attached_to: hcb_code ? { transaction_id: hcb_code.public_id, url: hcb_code_url(hcb_code) } : "receipt_bin"
    }
  rescue ActiveRecord::RecordInvalid => e
    render_error(:unprocessable_content, e.record.errors.full_messages.to_sentence)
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

    # The user's access may have changed since the URL was made.
    McpService::ReceiptUpload.authorize!(McpService::Context.new(user: current_user, token: current_token), @ledger_item) if @ledger_item

    # Only once the upload is allowed, so a refused one doesn't count as use.
    current_token.touch_last_used_at
  rescue Authz::NotAuthorized
    render_error(:forbidden, "You don't have permission to upload receipts to this transaction.")
  rescue McpService::Tools::InvalidArgument => e
    render_error(:forbidden, e.message)
  end

  def render_error(status, message)
    render json: { error: message }, status:
  end

  def info_for_paper_trail
    { api_token_id: current_token&.id }
  end

end
