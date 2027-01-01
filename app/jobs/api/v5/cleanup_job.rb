# frozen_string_literal: true

module Api
  module V5
    # Deletes what the v5 API only keeps for a while.
    class CleanupJob < ApplicationJob
      queue_as :low

      def perform
        ApiConfirmation.overdue.update_all(status: :expired, updated_at: Time.current)
        ApiConfirmation.where(created_at: ..ApiConfirmation::RETENTION.ago).in_batches.delete_all
        ApiIdempotencyKey.expired.in_batches.delete_all
        ApiEvent.expired.in_batches.delete_all
        ActiveStorage::Blob.where("key LIKE ?", "#{GeneratedFiles::PREFIX}%").where(created_at: ..1.day.ago).find_each(&:purge)
        ApiUpload.stale.find_each do |upload|
          upload.file.purge
          upload.destroy!
        end
      end

    end
  end
end
