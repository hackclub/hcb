# frozen_string_literal: true

module Api
  module V5
    # Raise this from a service when something it needs, like a provider, timed
    # out or is down. The caller gets a 503 and can retry.
    class Unavailable < StandardError; end
  end
end
