# frozen_string_literal: true

json.id event.public_id
json.object "event"
v5_field json, event, :event_type, as: :type
v5_field json, event, :resource_type
v5_field json, event, :resource_public_id, as: :resource_id
v5_field(json, event, :event_id, as: :organization_id) { event.event&.public_id }
v5_field json, event, :created_at
