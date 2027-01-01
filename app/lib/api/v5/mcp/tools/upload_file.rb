# frozen_string_literal: true

module Api
  module V5
    module Mcp
      module Tools
        class UploadFile < Base
          # Per user. Each download can hold a web thread for a while.
          DOWNLOADS_PER_MINUTE = 10

          tool_name "hcb_upload_file"
          title "Upload a file to HCB"
          description <<~TEXT.squish
            Uploads a file and returns its ID, to use as upload_id in another request. If you can make HTTP requests, leave out data and url,
            give byte_size, and PUT the file to the upload_url you get back, with its upload_headers. For a link that downloads the file
            without signing in, give url. Use data only for very small files.
          TEXT
          input_schema(
            properties: {
              filename: { type: "string", minLength: 1, maxLength: 255, description: "The file's name." },
              content_type: { type: "string", minLength: 1, maxLength: 255, description: "The file's type, like application/pdf." },
              byte_size: { type: "integer", minimum: 1, description: "The file's size in bytes. Needed when you upload it yourself." },
              data: { type: "string", description: "The file itself, in base64." },
              url: { type: "string", description: "An http or https link to the file." }
            },
            required: %w[filename content_type]
          )
          annotations(read_only_hint: false, destructive_hint: false, idempotent_hint: false, open_world_hint: true)

          class << self
            private

            def perform(dispatcher, context, filename:, content_type:, byte_size: nil, data: nil, url: nil)
              # Before fetching anything for someone who can't keep it
              raise Api::V5::Error.insufficient_scope("uploads:write") unless context.api.scope?("uploads:write")
              return from_url(dispatcher, context, url, filename) if url.present?
              return from_data(dispatcher, data, filename, content_type) if data.present?

              dispatcher.call("uploads.create", body: { filename:, content_type:, byte_size: }.compact, internal: true)
            end

            def from_data(dispatcher, data, filename, content_type)
              return dispatcher.failure("arguments_too_large", "The file is too large to send as data. Leave it out and upload the file yourself.") if data.bytesize > Dispatcher::MAX_ARGUMENTS

              upload(dispatcher, StringIO.new(Base64.strict_decode64(data)), filename, content_type)
            rescue ArgumentError
              dispatcher.failure("invalid_request", "data isn't valid base64.")
            end

            def from_url(dispatcher, context, url, filename)
              if Rails.cache.increment("v5_mcp_downloads:#{context.user.id}", 1, expires_in: 1.minute).to_i > DOWNLOADS_PER_MINUTE
                raise Api::V5::Error.rate_limited(retry_after: 60)
              end

              McpService::ReceiptDownload.open(url, name: filename) do |download|
                upload(dispatcher, download[:io], download[:filename], download[:content_type])
              end
            rescue McpService::Tools::InvalidArgument => e
              dispatcher.failure("invalid_request", e.message.gsub("file_url", "url"))
            end

            def upload(dispatcher, io, filename, content_type)
              file = Rack::Multipart::UploadedFile.new(io:, filename:, content_type:)

              dispatcher.call("uploads.create", file:, internal: true)
            end

          end

        end
      end
    end
  end
end
