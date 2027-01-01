# frozen_string_literal: true

module Api
  module V5
    module RateLimiting
      extend ActiveSupport::Concern

      private

      def rate_limit!
        # The MCP dispatcher has already counted the request
        return if request.env["hcb.api.rate_limited"]

        Api::V5::RateLimiter.check!(
          rate_class: current_operation.rate, authorization: current_authorization, user: current_user, ip: request.remote_ip
        )
      end

    end
  end
end
