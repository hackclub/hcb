# frozen_string_literal: true

# Turns away receipt files sent to MCP upload URLs (McpReceiptsController) that
# are over HCB's size limit, going by their Content-Length. It sits ahead of
# Rack::MethodOverride, which parses a multipart POST body into tempfiles, so a
# check in the controller (or in Rack::Attack, which runs later) would come too
# late to save that. Puma has already received the body by then; this saves
# parsing it, not receiving it. A body sent without a Content-Length still meets
# Receipt's own size validation.
class McpReceiptUploadSizeLimit
  PATH = "/mcp/receipts"
  STAGED_PATH = "/mcp/receipts/staged"

  def initialize(app)
    @app = app
  end

  def call(env)
    request = Rack::Request.new(env)

    limit = max_bytes_for(request)
    if limit && request.content_length.to_i > limit
      message = "The file is too large (the limit is #{Receipt::MAX_FILE_SIZE / 1.megabyte} MB)."
      return [413, { "content-type" => "application/json" }, [{ error: message }.to_json]]
    end

    @app.call(env)
  end

  # Normalized the way the router does, so //mcp/receipts and
  # /mcp/receipts/ (which reach the same action) match too.
  def self.upload_path?(path)
    ActionDispatch::Journey::Router::Utils.normalize_path(path) == PATH
  end

  def self.staged_upload_path?(path)
    ActionDispatch::Journey::Router::Utils.normalize_path(path) == STAGED_PATH
  end

  private

  def max_bytes_for(request)
    if request.post? && self.class.upload_path?(request.path_info)
      # Room for the multipart boundary and part headers around the file.
      Receipt::MAX_FILE_SIZE + 1.megabyte
    elsif request.put? && self.class.staged_upload_path?(request.path_info)
      Receipt::MAX_FILE_SIZE
    end
  end

end
