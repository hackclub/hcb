# frozen_string_literal: true

module Api
  module V5
    # Documents made when they're asked for, like a letter. The file is kept for
    # the rest of the hour, so asking again is cheap, and CleanupJob deletes it.
    module GeneratedFiles
      extend ActiveSupport::Concern

      PREFIX = "api-v5-generated/"

      private

      # Renders the `file` object. `key` has to name everything the document
      # depends on, including what the caller may see in it.
      def v5_generated_file(key:, filename:, content_type: "application/pdf")
        digest = Digest::SHA256.hexdigest([key, Time.current.beginning_of_hour.to_i].join(":"))
        blob = ActiveStorage::Blob.find_by(key: PREFIX + digest)
        blob ||= ActiveStorage::Blob.create_and_upload!(key: PREFIX + digest, io: StringIO.new(yield), filename:, content_type:, identify: false)

        render "api/v5/shared/file", locals: { blob: }
      rescue ActiveRecord::RecordNotUnique
        render "api/v5/shared/file", locals: { blob: ActiveStorage::Blob.find_by!(key: PREFIX + digest) }
      end

    end
  end
end
