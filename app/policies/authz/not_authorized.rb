# frozen_string_literal: true

module Authz
  # Matches the "not authorized" error of either gem while HCB uses both:
  #
  #   rescue Authz::NotAuthorized
  #   rescue_from Authz::NotAuthorized, with: :user_not_authorized
  #
  # Only ActionPolicy::Unauthorized, never ActionPolicy::Error: a misspelled
  # rule or a missing authorize! must still fail loudly, not look like a denial.
  module NotAuthorized
    def self.===(error)
      error.is_a?(Pundit::NotAuthorizedError) || error.is_a?(ActionPolicy::Unauthorized)
    end
  end
end
