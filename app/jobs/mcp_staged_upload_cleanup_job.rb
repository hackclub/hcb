# frozen_string_literal: true

# Purges an unattached ActiveStorage::Blob staged by the MCP Files upload
# endpoint (McpReceiptsController#stage) after its requestState expires. If the
# retry finalized the blob into a Receipt, it now has an attachment and is left
# untouched.
class McpStagedUploadCleanupJob < ApplicationJob
  queue_as :default

  def perform(blob_id)
    blob = ActiveStorage::Blob.find_by(id: blob_id)
    return if blob.nil?
    return unless blob.metadata["mcp_staged_upload"]
    return if blob.attachments.exists?

    blob.purge
  end

end
