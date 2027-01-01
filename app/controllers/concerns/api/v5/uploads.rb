# frozen_string_literal: true

module Api
  module V5
    # Takes the file a request refers to by `upload_id`.
    module Uploads
      extend ActiveSupport::Concern

      private

      # Uses the upload up. Call it inside the transaction that attaches the file,
      # so that a failure gives the upload back.
      #
      #   upload = consume_upload!(v5_params[:upload_id], param: "upload_id", accept: %w[application/pdf])
      #   record.file.attach(upload.file.blob)
      def consume_upload!(id, param:, accept:, max_bytes: Receipt::MAX_FILE_SIZE)
        upload = validate_upload!(id, param:, accept:, max_bytes:)
        used = ApiUpload.where(id: upload.id, status: :ready).update_all(status: :consumed, consumed_at: Time.current, updated_at: Time.current)
        raise upload_not_ready(param) if used.zero?

        upload.reload
      end

      # Makes every check without using the upload, for `validate_<action>`.
      # `accept` is a list of content types and patterns.
      def validate_upload!(id, param:, accept:, max_bytes: Receipt::MAX_FILE_SIZE)
        upload = find_visible!(ApiUpload, id, param:)
        upload.check_for_file!
        raise upload_not_ready(param) unless upload.usable?

        blob = upload.file.blob
        # What the file is, whatever it was said to be
        type = blob.open { |file| Marcel::MimeType.for(file, name: blob.filename.to_s, declared_type: blob.content_type) }
        unless Array(accept).any? { |allowed| allowed === type } # rubocop:disable Style/CaseEquality
          raise Api::V5::Error.new(422, "file_not_accepted", "This type of file can't be used here.", param:)
        end
        if blob.byte_size > max_bytes
          raise Api::V5::Error.new(422, "file_not_accepted", "The file can be at most #{max_bytes / 1.megabyte} MB.", param:)
        end

        blob.update!(content_type: type) if blob.content_type != type
        upload
      end

      def upload_not_ready(param)
        Api::V5::Error.new(422, "upload_not_ready", "This upload has no file yet, has expired, or was already used.", param:)
      end

    end
  end
end
