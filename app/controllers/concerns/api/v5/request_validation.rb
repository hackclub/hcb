# frozen_string_literal: true

module Api
  module V5
    # Checks the request against the operation's documentation before anything is
    # loaded. Controllers read what was sent through `v5_params` only.
    module RequestValidation
      extend ActiveSupport::Concern

      MAX_BODY_BYTES = 1.megabyte
      IDEMPOTENCY_KEY = /\A[\x20-\x7e]{1,255}\z/
      # The largest integer the database can hold
      MAX_INTEGER = (2**63) - 1

      private

      # Everything the caller sent, typed and with symbol keys. A key they didn't
      # send isn't here, so `key?` tells "not sent" from null.
      attr_reader :v5_params

      def query_params = @query_params || {}
      def body_params = @body_params || {}
      def expand_names = query_params.fetch("expand", [])

      def parse_and_validate_request!
        @query_params = parse_query
        @body_params = current_operation.get? ? {} : parse_body

        problems = query_problems + body_problems
        raise Api::V5::Error.invalid_request_entries(problems) if problems.any?

        @v5_params = query_params.merge(body_params).deep_symbolize_keys
        check_expand!
        check_idempotency_key!
        decode_cursor!
        enforce_expand_scopes!
      end

      def query_schema
        @query_schema ||= begin
          documented = Openapi::Loader.parameters(current_operation).select { |parameter| parameter["in"] == "query" }
          {
            "type"                 => "object",
            "additionalProperties" => false,
            "required"             => documented.select { |parameter| parameter["required"] }.pluck("name"),
            "properties"           => documented.to_h { |parameter| [parameter["name"], parameter["schema"]] },
          }
        end
      end

      # Query values are strings. Each becomes the type its schema says, if it
      # reads as one, and otherwise stays as it is and fails validation.
      def parse_query
        request.query_parameters.to_h do |name, value|
          schema = query_schema["properties"][name]
          [name, schema && value.is_a?(String) ? coerce(value, schema) : value]
        end
      end

      def coerce(value, schema)
        types = Array(schema["type"])
        return value.split(",", -1).map { |item| coerce(item, schema["items"] || {}) } if types.include?("array")
        return value.to_i if types.include?("integer") && value.match?(/\A-?\d{1,19}\z/)
        return value == "true" if types.include?("boolean") && value.in?(%w[true false])

        value
      end

      def parse_body
        return parse_upload if multipart_allowed? && request.media_type == "multipart/form-data"

        raw = request.raw_post
        return {} if raw.blank?
        raise Api::V5::Error.invalid_request("The body is over #{MAX_BODY_BYTES / 1.megabyte} MB.", status: 413) if raw.bytesize > MAX_BODY_BYTES
        raise Api::V5::Error.invalid_request("Send the body as application/json.", status: 415) unless request.media_type == "application/json"

        body = JSON.parse(raw.dup.force_encoding(Encoding::UTF_8), max_nesting: 20)
        raise Api::V5::Error.invalid_request("The body must be a JSON object.") unless body.is_a?(Hash)

        body
      rescue JSON::ParserError, EncodingError
        raise Api::V5::Error.invalid_request("The body isn't valid JSON.")
      end

      # Only uploads take a file in the request
      def multipart_allowed? = false
      def parse_upload = {}

      def query_problems
        unreadable(query_params) + SchemaValidator.problems(query_schema, query_params)
      end

      def body_problems
        return [] if current_operation.get? || @multipart

        unreadable(body_params) + SchemaValidator.problems(Openapi::Loader.request_schema(current_operation), body_params)
      end

      # Text the database can't store, and numbers it can't hold.
      def unreadable(node, param = nil)
        case node
        when Hash then node.flat_map { |key, value| unreadable(value, [param, key].compact.join(".")) }
        when Array then node.each_with_index.flat_map { |value, index| unreadable(value, "#{param}[#{index}]") }
        when String
          node.valid_encoding? && !node.include?("\0") ? [] : [{ param:, code: "invalid", message: "#{param} has characters that can't be stored." }]
        when Integer
          node.abs <= MAX_INTEGER ? [] : [{ param:, code: "out_of_range", message: "#{param} is out of range." }]
        else []
        end
      end

      def check_expand!
        unknown = expand_names - current_operation.expand.keys
        unknown += (expand_names - unknown).reject { |name| Openapi::Loader.expandable_object(current_operation, name) }
        return if unknown.empty?

        raise Api::V5::Error.invalid_request("expand doesn't support #{unknown.first.to_s.truncate(50)} here.", param: "expand")
      end

      def check_idempotency_key!
        return if current_operation.idempotency == :none

        sent = request.headers["Idempotency-Key"]
        if sent.blank?
          return if current_operation.idempotency == :optional
          # An AI app's first try has no key. Its approved retry always does
          return if Current.api_transport == :mcp && current_operation.confirmed?

          raise Api::V5::Error.new(400, "idempotency_key_required", "Send an Idempotency-Key header with this request.", param: "Idempotency-Key")
        end

        @idempotency_key = ApiIdempotencyKey.normalize(sent)
        return if @idempotency_key.match?(IDEMPOTENCY_KEY)

        raise Api::V5::Error.invalid_request("Idempotency-Key must be 1 to 255 printable ASCII characters.", param: "Idempotency-Key")
      end

      def decode_cursor!
        return if !current_operation.paginated? || query_params["after"].nil?

        @cursor = Api::V5::Cursor.decode(query_params["after"], operation: current_operation, filters: cursor_filters)
      end

      def cursor_filters = query_params.except("limit", "after", "expand")

    end
  end
end
