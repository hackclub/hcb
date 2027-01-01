# frozen_string_literal: true

module Api
  module V5
    # Where a list left off. Encrypted, so a client can't read or change it, and
    # tied to the operation and filters it was made for.
    module Cursor
      VERSION = 1

      module_function

      def encode(keys, operation:, filters:)
        payload = { "v" => VERSION, "op" => operation.id, "f" => fingerprint(filters), "k" => keys }

        encryptor.encrypt_and_sign(payload)
      end

      def decode(token, operation:, filters:)
        payload = encryptor.decrypt_and_verify(token)
        valid = payload["v"] == VERSION && payload["op"] == operation.id && payload["f"] == fingerprint(filters)
        valid ? payload["k"] : raise(unusable)
      rescue ActiveSupport::MessageEncryptor::InvalidMessage
        raise unusable
      end

      def fingerprint(filters) = Digest::SHA256.hexdigest(RequestDigest.canonical(filters)).first(16)

      def encryptor
        @encryptor ||= ActiveSupport::MessageEncryptor.new(
          Rails.application.key_generator.generate_key("api.v5.cursor", 32), cipher: "aes-256-gcm", serializer: JSON, url_safe: true
        )
      end

      def unusable
        Api::V5::Error.invalid_request("after must be the next_cursor of the same list with the same filters.", param: "after")
      end
    end
  end
end
