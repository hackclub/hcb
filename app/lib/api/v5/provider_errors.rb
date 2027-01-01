# frozen_string_literal: true

module Api
  module V5
    # Turns a provider's exceptions into API errors. One that isn't registered
    # is a 500. The provider's own message never reaches the caller.
    module ProviderErrors
      KINDS = [:provider_declined, :service_unavailable].freeze

      Registration = Data.define(:kind, :report)
      @registrations = {}

      class << self
        # Subclasses count too, unless they're registered themselves. Pass
        # `report: true` if the exception can also mean a bug on our side.
        def register(*exception_classes, as:, report: false)
          raise ArgumentError, "unknown kind: #{as.inspect}" unless KINDS.include?(as)

          exception_classes.each { |exception_class| @registrations[exception_class] = Registration.new(kind: as, report:) }
        end

        # The Api::V5::Error for this exception, or nil if it isn't registered.
        def call(exception)
          kind = registration(exception)&.kind

          Error.public_send(kind) if kind
        end

        def report?(exception) = registration(exception)&.report || false

        private

        def registration(exception)
          exception.class.ancestors.lazy.filter_map { |ancestor| @registrations[ancestor] }.first
        end

      end

      register Stripe::CardError, as: :provider_declined
      # Stripe raises this for a refusal and for a request we built wrong
      register Stripe::InvalidRequestError, as: :provider_declined, report: true
      register Stripe::APIConnectionError, Stripe::RateLimitError, Stripe::APIError, Stripe::AuthenticationError,
               as: :service_unavailable
    end
  end
end
