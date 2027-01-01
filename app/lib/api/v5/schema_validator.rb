# frozen_string_literal: true

module Api
  module V5
    # Checks data against a JSON Schema and says what's wrong the way the API
    # does: a list of { param:, code:, message: }.
    module SchemaValidator
      CODES = {
        "maxLength"        => "too_long",
        "minLength"        => "too_short",
        "maxItems"         => "out_of_range",
        "minItems"         => "out_of_range",
        "minimum"          => "out_of_range",
        "maximum"          => "out_of_range",
        "exclusiveMinimum" => "out_of_range",
        "exclusiveMaximum" => "out_of_range",
      }.freeze

      @compiled = Concurrent::Map.new

      class << self
        def problems(schema, data)
          compiled = @compiled.compute_if_absent(schema) { JSONSchemer.schema(schema) }

          compiled.validate(data).flat_map { |error| entries(error) }.uniq
        end

        private

        def entries(error)
          param = param_name(error["data_pointer"])
          missing = error.dig("details", "missing_keys")
          return missing.map { |key| entry([param, key].compact_blank.join("."), "missing") } if missing
          # The schema of a key that isn't allowed is `false`
          return [entry(param, "unknown")] if error["schema"] == false

          [entry(param, CODES.fetch(error["type"], "invalid"), error["schema"])]
        end

        # "/line_items/0/amount_cents" is line_items[0].amount_cents
        def param_name(pointer)
          pointer.split("/").drop(1).reduce("") do |name, part|
            part = part.gsub("~1", "/").gsub("~0", "~")
            next "#{name}[#{part}]" if part.match?(/\A\d+\z/) && name.present?

            name.empty? ? part : "#{name}.#{part}"
          end
        end

        def entry(param, code, schema = {})
          { param: param.presence, code:, message: message(param.presence || "The request", code, schema) }
        end

        def message(name, code, schema)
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
end
