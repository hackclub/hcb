# frozen_string_literal: true

module Api
  module V5
    # The types of object that can be searched at once. A provider answers
    #
    #   scope                   the scope a token needs to find them
    #   model                   what to search
    #   search(relation, query) the matches among `relation`, which is already scoped
    #   title(record, view)     what to call one, from fields the caller can see
    #   organization(record)    which organization it belongs to
    module Search
      class << self
        def register(type, provider)
          raise ArgumentError, "#{type} isn't a registered search type" unless Openapi::Loader.registry["search_types"].include?(type.to_s)

          registered[type.to_s] = provider
        end

        # In the order of the registry.
        def providers
          Registrations.load!
          registered.slice(*Openapi::Loader.registry["search_types"])
        end

        private

        def registered = @registered ||= {}

      end
    end
  end
end
