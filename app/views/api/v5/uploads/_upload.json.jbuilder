# frozen_string_literal: true

json.id upload.public_id
json.object "upload"
v5_field(json, upload, :status) { upload.api_status }
v5_fields json, upload, :filename, :content_type, :byte_size, :expires_at, :created_at
