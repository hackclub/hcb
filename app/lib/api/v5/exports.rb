# frozen_string_literal: true

module Api
  module V5
    # The kinds of file that can be exported. One that matches a list takes the
    # list's filters and holds the rows the list would return:
    #
    #   Exports.register "tags", formats: %w[csv], list: "tags.list", job: Api::V5::TagsExportJob
    #
    # One without a list names its own rule (asked about the organization) and filters.
    module Exports
      Type = Data.define(:name, :formats, :list, :rule, :filters, :job, :scope) do
        def operation = list && OperationRegistry.fetch(list)
        def read_scope = scope || operation.scope

        # Query parameters of the list, or the ones it was registered with
        def parameters
          return filters if list.nil?

          Openapi::Loader.parameters(operation).select { |parameter| parameter["in"] == "query" }
                         .reject { |parameter| parameter["name"].in?(%w[limit after expand]) }
        end
      end

      class << self
        def register(name, formats:, job:, list: nil, rule: nil, filters: [], scope: nil)
          allowed = Openapi::Loader.registry["export_types"].fetch(name) { raise ArgumentError, "#{name} isn't a registered export type" }
          raise ArgumentError, "#{name} can't be #{(formats - allowed).to_sentence}" if (formats - allowed).any?
          raise ArgumentError, "#{name}: pass list:, or rule: and scope:" if list.nil? && (rule.nil? || scope.nil?)

          registered[name] = Type.new(name:, formats:, list:, rule:, filters:, job:, scope:)
        end

        def find(name)
          Registrations.load!
          registered[name]
        end

        private

        def registered = @registered ||= {}

      end
    end
  end
end
