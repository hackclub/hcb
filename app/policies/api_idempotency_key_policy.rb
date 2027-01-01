# frozen_string_literal: true

# Nobody asks about these. What one holds was already shown to its caller once.
class ApiIdempotencyKeyPolicy < ApplicationPolicy
  secret :response_body

end
