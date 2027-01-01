# frozen_string_literal: true

module Api
  module V5
    module Openapi
      # Reads openapi/v5: the registry of public names, and the hand-written
      # documentation of each resource. Adds to each schema what every operation
      # shares, so nobody has to repeat it.
      module Loader
        DIRECTORY = Rails.root.join("openapi/v5")
        FILE_REFERENCE = /\A(?:\.\.\/)?components\/(?<file>[a-z_]+)\.yml#\/(?<key>[a-z_]+)\z/
        SCHEMA_REFERENCE = "#/components/schemas/"
        MAP_OF_BOOLEANS = { "type" => "object", "additionalProperties" => { "type" => "boolean" } }.freeze

        class << self
          # Specs add their own files
          def extra_directories = @extra_directories ||= []

          def registry
            @registry ||= directories.map { |directory| load(directory.join("registry.yml")) }.reduce do |all, more|
              all.deep_merge(more) { |_, one, other| one.is_a?(Array) ? one + other : other }
            end
          end

          # Every scope a token can have.
          def scopes
            @scopes ||= registry["scopes"].keys.flat_map { |name| ["#{name}:read", "#{name}:write"] } +
                        registry["platform_scopes"].keys + registry["marker_scopes"]
          end

          def object_for(resource)
            resources.dig(resource, "object") || objects_by_collection[resource] || resource.singularize
          end

          def singleton?(resource) = resource.in?(%w[user token])

          # The scope to read an object of this type, or nil when it has none.
          def read_scope(object)
            resource = registry["objects"].dig(object, "scope")
            resource && "#{resource}:read"
          end

          def resources
            @resources ||= directories.flat_map { |directory| directory.join("resources").glob("*.yml").sort }
                                      .to_h { |file| [file.basename(".yml").to_s, expand_files(load(file))] }
          end

          def operations = @operations ||= resources.values.map { |resource| resource["operations"] || {} }.reduce({}, :merge)
          def operation(id) = operations[id]

          # Object name to schema. A resource file describes its `object`, and any
          # others under `schemas`.
          def schemas
            @schemas ||= resources.values.each_with_object(shared_schemas) do |resource, all|
              all[resource["object"]] = object_schema(resource["schema"]) if resource["schema"]
              (resource["schemas"] || {}).each { |name, schema| all[name] = object_schema(schema) }
            end
          end

          def request_schema(operation)
            return if operation.get?

            request = operation.documentation["request"] || {}
            { "type" => "object", "additionalProperties" => false, "properties" => {} }.merge(request)
          end

          # Path and query parameters, hand-written and shared, as OpenAPI lists them.
          def parameters(operation)
            path = operation.path_template.scan(/\{(\w+)\}/).flatten.map do |name|
              { "name" => name, "in" => "path", "required" => true, "schema" => { "type" => "string" }, "description" => "The ID from the object's `id`." }
            end
            written = operation.documentation["parameters"] || []
            path.reject { |parameter| written.any? { it["name"] == parameter["name"] } } + written + shared_parameters(operation)
          end

          # `strict` closes every object that doesn't say it's open, so that a spec
          # fails for a field nobody documented.
          def response_schema(operation, strict: false)
            schema = bare_response_schema(operation)
            return if schema.nil?

            document = schema.merge("components" => { "schemas" => schemas.slice(*reachable(schema)) })
            strict ? close(document) : document
          end

          def error_schema = components("common")["error"]
          def components(file) = (@components ||= {})[file] ||= load(DIRECTORY.join("components/#{file}.yml"))

          # The object behind a relation that `expand` adds, from the `$ref` of the
          # property. nil when nothing serves that object.
          def expandable_object(operation, relation)
            property = schemas.dig(operation.object, "properties", relation)
            reference = references(property).first
            reference if reference && resources.values.any? { |resource| resource["object"] == reference }
          end

          def reset!
            @registry = @scopes = @resources = @operations = @schemas = @components = @objects_by_collection = nil
          end

          def references(node)
            case node
            when Hash then node.flat_map { |key, value| key == "$ref" && value.is_a?(String) ? [value.delete_prefix(SCHEMA_REFERENCE)] : references(value) }
            when Array then node.flat_map { |value| references(value) }
            else []
            end
          end

          def bare_response_schema(operation)
            response = operation.documentation["response"] || {}
            if (object = response["list_of"])
              {
                "type"       => "object",
                "required"   => %w[data has_more next_cursor],
                "properties" => {
                  "data"        => { "type" => "array", "items" => { "$ref" => "#{SCHEMA_REFERENCE}#{object}" } },
                  "has_more"    => { "type" => "boolean" },
                  "next_cursor" => { "type" => %w[string null] },
                },
              }
            elsif response["deleted"]
              { "$ref" => "#{SCHEMA_REFERENCE}deleted" }
            elsif (object = response["object"])
              { "$ref" => "#{SCHEMA_REFERENCE}#{object}" }
            elsif response["schema"]
              response["schema"]
            end
          end

          private

          def directories = [DIRECTORY, *extra_directories]
          def load(file) = YAML.safe_load_file(file, aliases: true) || {}

          def objects_by_collection
            @objects_by_collection ||= registry["objects"].each_with_object({}) do |(name, object), all|
              # The first object of a collection is the one its IDs belong to
              all[object["collection"]] ||= name if object["collection"]
            end
          end

          def shared_schemas = components("common").slice("deleted", "file")

          def object_schema(schema)
            return schema unless schema["type"] == "object" && schema["properties"]

            properties = { "permissions" => MAP_OF_BOOLEANS.merge("description" => "What the caller can do to this object now. Only on a single object, and only with a token.") }
            schema.merge("properties" => schema["properties"].reverse_merge(properties))
          end

          def expand_files(node)
            case node
            when Hash
              match = FILE_REFERENCE.match(node["$ref"]) if node["$ref"].is_a?(String)
              return node.transform_values { |value| expand_files(value) } if match.nil?

              components(match[:file]).fetch(match[:key]).merge(expand_files(node.except("$ref")))
            when Array then node.map { |value| expand_files(value) }
            else node
            end
          end

          def shared_parameters(operation)
            shared = components("parameters")
            names = []
            names.push("limit", "after") if operation.paginated?
            names << "sort_order" if operation.sortable?
            names.map { |name| shared.fetch(name) } + expand_parameter(operation)
          end

          def expand_parameter(operation)
            return [] if operation.expand.empty?

            [components("parameters").fetch("expand").merge("x-hcb-expand" => operation.expand)]
          end

          # Every schema a schema refers to, and the ones those refer to.
          def reachable(schema, seen = [])
            (references(schema) - seen).each do |name|
              next if seen.include?(name)

              seen << name
              # An object nobody has documented yet can hold anything
              reachable(schemas[name] ||= { "type" => "object", "additionalProperties" => true }, seen)
            end
            seen
          end

          def close(node, key = nil)
            case node
            when Hash
              closed = node.to_h { |name, value| [name, name.in?(%w[example examples enum const]) && key != "properties" ? value : close(value, name)] }
              object = key != "properties" && closed["properties"].is_a?(Hash) && !closed.key?("additionalProperties") && !closed.key?("components")
              object ? closed.merge("additionalProperties" => false) : closed
            when Array then node.map { |value| close(value) }
            else node
            end
          end

        end
      end
    end
  end
end
