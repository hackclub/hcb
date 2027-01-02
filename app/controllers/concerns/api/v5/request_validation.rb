# frozen_string_literal: true

module Api
  module V5
    # Checks the request against the operation's documentation before anything is
    # loaded. Controllers read what was sent through `v5_params` only.
    module RequestValidation
      extend ActiveSupport::Concern

      MAX_BODY_BYTES = 1.megabyte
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

      def query_problems
        unreadable(query_params) + SchemaValidator.problems(query_schema, query_params)
      end

      def body_problems
        return [] if current_operation.get?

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
    end
  end
end
