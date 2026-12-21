# frozen_string_literal: true

# Without the token itself, which is a secret (see User::PushTokenPolicy)
object_shape(json, @push_token, object_name: "push_token") {}
