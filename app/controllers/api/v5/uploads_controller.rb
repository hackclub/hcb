# frozen_string_literal: true

module Api
  module V5
    class UploadsController < ApplicationController
      operation :create, "uploads.create", scope: "uploads:write", confirmation: :none, rate: :upload, organization: :none,
                                           mcp: false, mcp_reason: "Use the hcb_upload_file tool."
      operation :show, "uploads.retrieve", scope: "uploads:write", organization: :none

      def show
        @upload = load!(ApiUpload)
        @upload.check_for_file!
        render :show
      end

      def create
        ApiUpload.transaction do
          @upload.save!
          @multipart ? attach_file : prepare_direct_upload
        end

        emit_location api_v5_upload_url(@upload.public_id)
        render :show, status: :created
      end

      private

      def prepare_create
        @upload = ApiUpload.new(api_authorization: current_authorization, user: current_user, status: @multipart ? :ready : :waiting_for_file)
        authorize_action!(@upload)
      end

      def validate_create
        @upload.assign_attributes(@multipart ? file_attributes : v5_params.slice(:filename, :content_type, :byte_size, :sha256))
        validate!(@upload)
      end

      def multipart_allowed? = action_name == "create"

      # The one request that isn't JSON: a `file` part with the file itself.
      def parse_upload
        @multipart = true
        parts = request.request_parameters
        unknown = parts.keys - ["file"]
        raise Api::V5::Error.invalid_request("#{unknown.first} isn't a parameter of this operation.", param: unknown.first) if unknown.any?

        @sent_file = parts["file"]
        unless @sent_file.is_a?(ActionDispatch::Http::UploadedFile)
          raise Api::V5::Error.invalid_request("Send the file in a part named file.", param: "file")
        end

        @multipart_digest = { "name" => @sent_file.original_filename, "sha256" => Digest::SHA256.file(@sent_file.path).hexdigest }
        {}
      end

      def file_attributes
        name = ActiveStorage::Filename.new(@sent_file.original_filename.to_s).sanitized.presence || "file"
        type = Marcel::MimeType.for(@sent_file.tempfile, name:, declared_type: @sent_file.content_type)
        @sent_file.tempfile.rewind

        { filename: name, content_type: type, byte_size: @sent_file.size, sha256: @multipart_digest["sha256"] }
      end

      def attach_file
        @upload.file.attach(io: @sent_file.tempfile, filename: @upload.filename, content_type: @upload.content_type)
      end

      # Where the client sends the file's bytes, with one PUT and no token.
      def prepare_direct_upload
        # Storage checks the size but not the contents: we don't know their MD5, and
        # check_for_file! compares the SHA-256 once they've arrived
        blob = ActiveStorage::Blob.create!(
          key: ActiveStorage::Blob.generate_unique_secure_token, filename: @upload.filename, content_type: @upload.content_type,
          byte_size: @upload.byte_size, metadata: { composed: true, identified: true, analyzed: true }, service_name: ActiveStorage::Blob.service.name
        )
        @upload.file.attach(blob)
        @upload.upload_url = blob.service_url_for_direct_upload(expires_in: ApiUpload::URL_LIFETIME)
        @upload.upload_headers = blob.service_headers_for_direct_upload
      end

      def param_names = { file: "file" }

    end
  end
end
