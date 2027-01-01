# frozen_string_literal: true

json.id tag.public_id
json.object "tag"
v5_expand json, tag, :organization, tag.event
v5_fields json, tag, :label, :color, :emoji
v5_field json, tag, :sort_index, as: :position
v5_field json, tag, :created_at
