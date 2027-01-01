# frozen_string_literal: true

json.object "intercom_token"
json.token @token
json.expires_at v5_value(@identity.expires_at)
