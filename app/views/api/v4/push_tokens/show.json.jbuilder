# frozen_string_literal: true

object_shape(json, @push_token, object_name: "push_token") do
  json.token @push_token.token
end
