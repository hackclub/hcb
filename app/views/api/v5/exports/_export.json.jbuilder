# frozen_string_literal: true

json.id export.public_id
json.object "export"
v5_field json, export, :status
v5_field json, export, :api_type, as: :type
v5_field json, export, :format
v5_field(json, export, :event_id, as: :organization_id) { export.event&.public_id }
v5_field(json, export, :parameters, as: :filters) { export.parameters.to_h.except("organization_id") }
v5_file json, :file, export.file, record: export, field: :file
v5_fields json, export, :created_at, :completed_at, :failed_at
