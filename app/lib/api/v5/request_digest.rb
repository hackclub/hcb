# frozen_string_literal: true

module Api
  module V5
    # A fingerprint of a request: the same for the same operation and parameters,
    # in whatever order they were written.
    module RequestDigest
      module_function

      def call(operation_id:, path_params:, query:, body:)
        Digest::SHA256.hexdigest(canonical([operation_id, path_params, query, body]))
      end

      def canonical(value) = JSON.generate(sorted(value))

      def sorted(value)
        case value
        when Hash then value.sort_by { |key, _| key.to_s }.to_h { |key, item| [key.to_s, sorted(item)] }
        when Array then value.map { |item| sorted(item) }
        else value
        end
      end
    end
  end
end
