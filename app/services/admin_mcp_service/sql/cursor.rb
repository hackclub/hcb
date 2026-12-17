# frozen_string_literal: true

module AdminMcpService
  module Sql
    # Signed, user-bound, short-lived pagination cursor for Admin MCP SQL queries.
    module Cursor
      PURPOSE = "admin_mcp_sql_cursor"
      TTL = 15.minutes

      class InvalidCursor < StandardError; end

      class << self
        def encode(sql:, offset:, limit:, format:, user_id:)
          payload = {
            "d" => Digest::SHA256.hexdigest(sql),
            "o" => offset.to_i,
            "l" => limit.to_i,
            "f" => format.to_s,
            "u" => user_id.to_i
          }
          verifier.generate(payload, expires_in: TTL, purpose: PURPOSE)
        end

        def decode(cursor, sql:, user_id:)
          payload = verifier.verified(cursor.to_s, purpose: PURPOSE)
          raise InvalidCursor, "Invalid or expired cursor. Re-run the query without cursor." unless payload.is_a?(Hash)

          unless payload["u"] == user_id.to_i && payload["d"] == Digest::SHA256.hexdigest(sql)
            raise InvalidCursor, "Cursor does not match this query or caller."
          end

          {
            offset: payload.fetch("o").to_i,
            limit: payload.fetch("l").to_i,
            format: payload.fetch("f").to_s
          }
        rescue ActiveSupport::MessageVerifier::InvalidSignature, KeyError
          raise InvalidCursor, "Invalid or expired cursor. Re-run the query without cursor."
        end

        private

        def verifier
          @verifier ||= ActiveSupport::MessageVerifier.new(
            Rails.application.key_generator.generate_key(PURPOSE, 32),
            digest: "SHA256",
            serializer: JSON
          )
        end

      end

    end
  end
end
