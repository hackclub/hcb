# frozen_string_literal: true

module Api
  module V5
    # Staff scopes are reserved but can't be given to any token yet.
    def self.admin_phase? = false
  end
end
