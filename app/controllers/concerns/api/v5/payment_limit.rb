# frozen_string_literal: true

module Api
  module V5
    # A user can cap how much one payment made with a token can be.
    module PaymentLimit
      extend ActiveSupport::Concern

      private

      def enforce_payment_limit!
        return if performed?

        method = current_operation.payment_amount
        limit = api_access&.payment_limit_cents
        return if limit.nil? || method.nil? || method == :none || api_access.first_party?

        # No amount means this request sends no money (see the operation)
        amount_cents = send(method)
        return if amount_cents.nil? || amount_cents <= limit

        raise Api::V5::Error.new(403, "payment_limit_exceeded", "This token can't send more than #{limit} cents at a time.", limit_cents: limit)
      end

    end
  end
end
