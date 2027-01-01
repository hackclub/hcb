# frozen_string_literal: true

module Api
  module V5
    # Turns a provider's exceptions into API errors. One that isn't registered
    # is a 500. The provider's own message never reaches the caller.
    module ProviderErrors
      KINDS = [:provider_declined, :service_unavailable].freeze

      @kinds = {}

      class << self
        # Subclasses count too, unless they're registered themselves.
        def register(*exception_classes, as:)
          raise ArgumentError, "unknown kind: #{as.inspect}" unless KINDS.include?(as)

          exception_classes.each { |exception_class| @kinds[exception_class] = as }
        end

        # The Api::V5::Error for this exception, or nil if it isn't registered.
        def call(exception)
          kind = exception.class.ancestors.lazy.filter_map { |ancestor| @kinds[ancestor] }.first

          Error.public_send(kind) if kind
        end

      end

      register Stripe::CardError, Stripe::InvalidRequestError, as: :provider_declined
      register Stripe::APIConnectionError, Stripe::RateLimitError, Stripe::APIError, Stripe::AuthenticationError,
               as: :service_unavailable
    end
  end
end
