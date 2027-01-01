# frozen_string_literal: true

module Api
  module V5
    module Openapi
      # Writes openapi/v5/openapi.json from the controllers' declarations, the
      # routes and the hand-written files. Lists everything that's missing first.
      module Builder
        OUTPUT = Loader::DIRECTORY.join("openapi.json")

        class Invalid < StandardError; end

        class << self
          def build
            found = problems
            raise Invalid, found.join("\n") if found.any?

            "#{JSON.pretty_generate(sort(document))}\n"
          end

          def write = File.write(OUTPUT, build)

          def problems
            undocumented = operations.reject { |operation| Loader.operation(operation.id) }.map { |operation| "#{operation.id} isn't documented in openapi/v5/resources" }
            unknown = (Loader.operations.keys - OperationRegistry.all.map(&:id)).map { |id| "#{id} is documented, but no controller has it" }

            undocumented + unknown + operations.flat_map { |operation| operation_problems(operation) } + object_problems
          end

          private

          def operations = OperationRegistry.all.reject { |operation| operation.resource == "fixtures" }

          def operation_problems(operation)
            documentation = Loader.operation(operation.id) or return []

            missing = %w[summary description response example].reject { |key| documentation.key?(key) }.map { |key| "#{operation.id} has no #{key}" }
            codes = ((documentation["errors"] || []) - Loader.registry["error_codes"].keys).map { |code| "#{operation.id} lists the unknown error #{code}" }
            described = Loader.parameters(operation).select { |parameter| parameter["description"].blank? }.map { |parameter| "#{operation.id} doesn't describe #{parameter["name"]}" }
            request = documentation["request"] ? property_problems(operation.id, documentation["request"]) : []
            expanded = operation.expand.keys.reject { |name| Loader.schemas.dig(operation.object, "properties", name) }.map { |name| "#{operation.id} can expand #{name}, which #{operation.object} doesn't document" }

            missing + codes + described + request + expanded
          end

          def object_problems
            Loader.resources.flat_map do |name, resource|
              next [] if resource["object"].nil?

              registered = Loader.registry["objects"].key?(resource["object"]) ? [] : ["#{name}: the object #{resource["object"]} isn't registered"]
              unknown = resource["prefix"] && !Loader.registry["prefixes"].include?(resource["prefix"]) ? ["#{name}: the prefix #{resource["prefix"]} isn't registered"] : []
              registered + unknown + (resource["schema"] ? property_problems(resource["object"], resource["schema"]) : [])
            end
          end

          def property_problems(name, schema)
            (schema["properties"] || {}).flat_map do |key, property|
              next [] if key == "permissions"

              ["#{name}.#{key} has no description"].reject { property["description"].present? } + ["#{name}.#{key} has no example"].reject { property.key?("example") || property["properties"] }
            end
          end

          def document
            paths = operations.group_by(&:path_template).transform_values do |list|
              list.to_h { |operation| [operation.method.downcase, describe(operation)] }
            end

            {
              "openapi" => "3.1.0", "jsonSchemaDialect" => "https://json-schema.org/draft/2020-12/schema",
              "info" => { "title" => "HCB API", "version" => "5.0.0", "description" => "The API of HCB, Hack Club's fiscal sponsorship platform." },
              "servers" => [{ "url" => "https://hcb.hackclub.com" }], "paths" => paths,
              "components" => { "schemas" => Loader.schemas.merge("error" => Loader.error_schema), "securitySchemes" => { "token" => { "type" => "http", "scheme" => "bearer" } } }
            }
          end

          def describe(operation)
            {
              "operationId" => operation.id, "summary" => operation.summary, "description" => operation.description, "tags" => [operation.resource],
              "security" => [{ "token" => [] }, *({} if operation.anonymous?)], "parameters" => Loader.parameters(operation),
              "requestBody" => request_body(operation), "responses" => responses(operation), **extensions(operation)
            }.compact
          end

          def request_body(operation)
            schema = Loader.request_schema(operation)
            return if schema.nil? || schema["properties"].empty?

            { "required" => schema["required"].present?, "content" => { "application/json" => { "schema" => schema, "example" => operation.documentation["example"] } } }
          end

          def responses(operation)
            status = operation.documentation.dig("response", "status") || 200
            schema = Loader.bare_response_schema(operation)
            codes = operation.documentation["errors"] || []

            { status.to_s => { "description" => "It worked.", "content" => { "application/json" => { "schema" => schema } } },
              "default" => { "description" => "It didn't work.#{" Errors of its own: #{codes.join(", ")}." if codes.any?}", "content" => { "application/json" => { "schema" => { "$ref" => "#/components/schemas/error" } } } } }
          end

          def extensions(operation)
            {
              "x-hcb-scope" => operation.scope, "x-hcb-also-requires" => operation.also_requires, "x-hcb-anonymous" => operation.anonymous?,
              "x-hcb-first-party" => operation.first_party?, "x-hcb-confirmation" => operation.confirmed? ? "required" : "none",
              "x-hcb-idempotency" => operation.idempotency, "x-hcb-mcp" => { "available" => operation.mcp?, "reason" => operation.mcp_reason }.compact,
              "x-hcb-rate" => operation.rate, "x-hcb-feature" => operation.feature, "x-hcb-admin" => operation.admin, "x-hcb-keywords" => operation.keywords.presence
            }.compact
          end

          def sort(node)
            case node
            when Hash then node.to_h { |key, value| [key.to_s, sort(value)] }.sort.to_h
            when Array then node.map { |value| sort(value) }
            when Symbol then node.to_s
            else node
            end
          end

        end
      end
    end
  end
end
