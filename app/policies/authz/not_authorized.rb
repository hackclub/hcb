# frozen_string_literal: true

module Authz
  # Any denial, for `rescue` and `rescue_from`. Not ActionPolicy::Error, so a
  # misspelled rule still fails loudly. Drop Pundit's half with Pundit.
  module NotAuthorized
    def self.===(error)
      error.is_a?(Pundit::NotAuthorizedError) || error.is_a?(ActionPolicy::Unauthorized) || error.is_a?(Authz::Forbidden)
    end
  end
end
