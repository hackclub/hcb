# frozen_string_literal: true

# A payment that remembers the Idempotency-Key it was created with, so a retry
# finds it however late it comes. Has an `idempotency_key` and an
# `api_authorization_id` column with a unique index on the two.
module ApiIdempotent
  extend ActiveSupport::Concern

  class_methods do
    def find_by_idempotency(authorization, key)
      find_by(api_authorization_id: authorization.id, idempotency_key: key)
    end
  end
end
