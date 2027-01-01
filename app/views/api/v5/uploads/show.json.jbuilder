# frozen_string_literal: true

json.partial! "api/v5/uploads/upload", upload: @upload
if @upload_url
  v5_field(json, @upload, :upload_url) { @upload_url }
  v5_field(json, @upload, :upload_headers) { @upload_headers }
end
v5_permissions json, @upload
