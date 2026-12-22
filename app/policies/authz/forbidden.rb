# frozen_string_literal: true

module Authz
  # A denial with no policy behind it, like a token missing a scope or a
  # signed link that doesn't match. Rescued with Authz::NotAuthorized.
  class Forbidden < StandardError
    def initialize(message = "Not authorized") = super

  end
end
