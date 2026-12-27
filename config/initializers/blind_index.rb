# frozen_string_literal: true

# Blind indexes default to Argon2id, which is slow on purpose. In test, use the
# cheapest setting so every record with an encrypted, indexed field saves fast.
if Rails.env.test?
  BlindIndex.default_options = { algorithm: :pbkdf2_sha256, cost: { iterations: 1 } }
end
