# frozen_string_literal: true

module Api
  module V5
    # Checks data against a JSON Schema and says what's wrong the way the API
    # does: a list of { param:, code:, message: }.
    module SchemaValidator
      CODES = {
        "required"             => "missing",
        "additionalProperties" => "unknown",
        "maxLength"            => "too_long",
        "minLength"            => "too_short",
        "maxItems"             => "out_of_range",
        "minItems"             => "out_of_range",
        "minimum"              => "out_of_range",
        "maximum"              => "out_of_range",
        "exclusiveMinimum"     => "out_of_range",
        "exclusiveMaximum"     => "out_of_range",
      }.freeze

      module_function

      def problems(schema, data)
        compiled(schema).validate(data).flat_map { |error| entries(error) }.uniq
      end

      def compiled(schema)
        @compiled ||= Concurrent::Map.new
        @compiled.compute_if_absent(schema) { JSONSchemer.schema(schema) }
      end

      def reset! = @compiled = nil

      def entries(error)
        keyword = error["schema_pointer"].split("/").last
        param = param_name(error["data_pointer"])

        if (missing = error.dig("details", "missing_keys"))
          return missing.map { |key| entry([param, key].compact_blank.join("."), "missing", error) }
        end

        code = error["schema"] == false ? "unknown" : CODES.fetch(CODES.key?(keyword) ? keyword : error["type"].to_s.camelize(:lower), "invalid")
        code = "unknown" if keyword == "additionalProperties"

        [entry(param, code, error)]
      end

      # "/line_items/0/amount_cents" is line_items[0].amount_cents
      def param_name(pointer)
        pointer.split("/").drop(1).reduce("") do |name, part|
          part = part.gsub("~1", "/").gsub("~0", "~")
          next "#{name}[#{part}]" if part.match?(/\A\d+\z/) && name.present?

          name.empty? ? part : "#{name}.#{part}"
        end
      end

      def entry(param, code, error)
        { param: param.presence, code:, message: message(param, code, error["schema"]) }
      end

      def message(param, code, schema)
        name = param.presence || "The request"
        schema = {} unless schema.is_a?(Hash)

        case code
        when "missing" then "#{name} is required."
        when "unknown" then "#{name} isn't a parameter of this operation."
        when "too_long" then "#{name} can be at most #{schema["maxLength"]} characters."
        when "too_short" then schema["minLength"] == 1 ? "#{name} can't be empty." : "#{name} must be at least #{schema["minLength"]} characters."
        when "out_of_range" then "#{name} is out of range#{range(schema)}."
        else
          schema["enum"] ? "#{name} must be one of: #{schema["enum"].compact.join(", ")}." : "#{name} isn't valid."
        end
      end

      def range(schema)
        low = schema["minimum"] || schema["minItems"]
        high = schema["maximum"] || schema["maxItems"]
        return " (#{low} to #{high})" if low && high
        return " (at least #{low})" if low

        " (at most #{high})" if high
      end
    end
  end
end
