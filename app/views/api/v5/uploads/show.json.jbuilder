# frozen_string_literal: true

json.partial! "api/v5/uploads/upload", upload: @upload
v5_fields json, @upload, :upload_url, :upload_headers if @upload.upload_url
v5_permissions json, @upload
