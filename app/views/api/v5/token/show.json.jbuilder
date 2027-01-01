# frozen_string_literal: true

json.object "token"
json.authorization_id @token.public_id
v5_fields json, @token, :kind
v5_field(json, @token, :name) { @token.display_name }
v5_field(json, @token, :user_id) { @token.user.public_id }
v5_field(json, @token, :scopes) { @token.scope_list }
v5_field json, @token, :all_organizations
v5_field(json, @token, :organizations, as: :organization_ids) { @token.all_organizations? ? [] : @token.organizations.map(&:public_id) }
v5_fields json, @token, :payment_limit_cents, :expires_at, :revoked_at, :created_at
v5_permissions json, @token
