# frozen_string_literal: true

module Api
  module V5
    # Every operation, built once from the routes and the controllers'
    # declarations. Raises when a route and a declaration don't match, so a
    # mistake stops the app from booting instead of failing a request.
    module OperationRegistry
      class Mismatch < StandardError; end

      ACTIONS = { "index" => "list", "show" => "retrieve", "destroy" => "delete" }.freeze

      class << self
        def fetch(id) = by_id.fetch(id)
        def find(id) = by_id[id]
        def for(controller_path, action) = by_action.fetch([controller_path, action.to_s])
        def all = by_id.values

        # Writes on one record, for its `permissions`.
        def member_operations_for(object)
          all.select { |operation| operation.object == object && !operation.get? && operation.member? }
        end

        # Whether anyone may fetch this type of object, so that its ID can be in a
        # public response.
        def anonymous_retrieve?(object)
          all.any? { |operation| operation.object == object && operation.public_action == "retrieve" && operation.anonymous? }
        end

        def reset! = @by_id = @by_action = nil

        private

        def by_id = @by_id ||= build.index_by(&:id)
        def by_action = @by_action ||= by_id.values.index_by { |operation| [operation.controller.controller_path, operation.action.to_s] }

        def build
          problems = []
          operations = routes.filter_map do |route|
            controller = "#{route[:controller]}_controller".camelize.constantize
            operation = controller.operations[route[:action].to_sym]
            next problems << "#{route[:method]} #{route[:path]} has no operation" && nil if operation.nil?

            operation.apply_route!(method: route[:method], path_template: route[:path])
          end

          problems.concat(mismatched(operations))
          raise Mismatch, problems.join("\n") if problems.any?

          operations
        end

        def mismatched(operations)
          repeated = operations.map(&:id).tally.select { |_, count| count > 1 }.keys.map { |id| "#{id} is declared twice" }
          unrouted = operations.map(&:controller).uniq.flat_map do |controller|
            (controller.operations.values - operations).map { |operation| "#{operation.id} has no route" }
          end
          misnamed = operations.filter_map do |operation|
            expected = ACTIONS.fetch(operation.action.to_s, operation.action.to_s)
            "#{operation.id} should end in .#{expected}" unless operation.public_action == expected
          end

          repeated + unrouted + misnamed
        end

        def routes
          Rails.application.routes_reloader.execute_unless_loaded
          Rails.application.routes.routes.filter_map do |route|
            path = route.path.spec.to_s.delete_suffix("(.:format)")
            controller = route.defaults[:controller]
            next unless path.start_with?("/api/v5/") && controller != "api/v5/not_found"
            # Rails draws a PUT beside every PATCH. ApplicationController refuses it.
            next if route.verb == "PUT"
            # Only specs define it
            next if controller == "api/v5/fixtures" && !Api::V5.const_defined?(:FixturesController)

            { method: route.verb, path: path.gsub(/:([a-z_]+)/, '{\1}'), controller:, action: route.defaults[:action] }
          end
        end

      end
    end
  end
end
