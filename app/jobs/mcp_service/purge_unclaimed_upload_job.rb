# frozen_string_literal: true

module McpService
  # Deletes a file sent to an upload link (McpService::ReceiptUpload) that was
  # never made into a receipt, once its upload_id has expired.
  class PurgeUnclaimedUploadJob < ApplicationJob
    queue_as :low
    discard_on ActiveRecord::RecordNotFound, ActiveJob::DeserializationError

    def perform(blob)
      # Locked like ReceiptUpload.claim!, so a receipt can't be made from the
      # file while it's being deleted.
      blob.with_lock do
        blob.purge unless blob.attachments.exists?
      end
    end

  end
end
