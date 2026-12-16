# frozen_string_literal: true

module Authz
  # Either gem's denial, for `rescue` and `rescue_from`. Not ActionPolicy::Error,
  # so a misspelled rule still fails loudly. Remove with Pundit.
  module NotAuthorized
    def self.===(error)
      error.is_a?(Pundit::NotAuthorizedError) || error.is_a?(ActionPolicy::Unauthorized)
    end
  end
end
