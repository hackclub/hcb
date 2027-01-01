# frozen_string_literal: true

module Api
  module V5
    # What each part of the API adds to the shared pieces: search, exports and the
    # `create_…` permissions of an organization. Each file in registrations/ has a
    # `register!` that runs once, the first time one of them is needed.
    module Registrations
      def self.load!
        return if @loaded

        @loaded = true
        Rails.root.glob("app/lib/api/v5/registrations/*.rb").sort.each do |file|
          const_get(file.basename(".rb").to_s.camelize).register!
        end
      end
    end
  end
end
