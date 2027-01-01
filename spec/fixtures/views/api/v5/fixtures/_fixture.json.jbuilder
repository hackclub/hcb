# frozen_string_literal: true

json.id fixture.public_id
json.object "fixture"
v5_expand json, fixture, :organization, fixture.event
v5_fields json, fixture, :name, :amount_cents, :status, :account_number, :created_at
v5_field(json, fixture, :user_id) { fixture.user&.public_id }
