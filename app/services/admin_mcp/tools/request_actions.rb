# frozen_string_literal: true

module AdminMcp
  module Tools
    class RequestActions < BaseTool
      class InputSchema < MCP::Tool::InputSchema
        def initialize(schema)
          super
          accepted = schema.deep_dup
          action_name = accepted.dig(:properties, :actions, :items, :properties, :action_name)
          action_name[:enum] += ActionRegistry::PROHIBITED
          @request_schema = MCP::Tool::InputSchema.new(accepted)
        end

        delegate :validate_arguments, to: :@request_schema

      end

      tool_name "request_actions"
      description "Request an ordered batch of HCB actions. Internal reversible actions may run immediately. Reference a preceding create_organization result with $step.<index>.id where an organization ID is accepted."
      input_schema(InputSchema.new(
                     properties: CONTEXT_PROPERTIES.merge(
                       actions: {
                         type: "array", minItems: 1, maxItems: 25,
                         items: {
                           type: "object", required: ["action_name"], additionalProperties: false,
                           properties: {
                             action_name: { type: "string", enum: ActionRegistry.action_names }, target_type: { type: ["string", "null"] },
                             target_id: { type: ["integer", "string", "null"] },
                             parameters: { type: "object", description: ActionRegistry.parameter_reference },
                             depends_on_index: { type: ["integer", "null"], minimum: 0 },
                           },
                         },
                       },
                       reason: { type: "string", minLength: 1, maxLength: 5000 },
                       idempotency_key: { type: "string", minLength: 1, maxLength: 255 }
                     ),
                     required: %w[actions reason idempotency_key]
                   ))

      def self.call(server_context:, **arguments)
        metadata = {}
        execute_with_logging(server_context:, arguments:, metadata:) do |context|
          actions, reason, idempotency_key = arguments.values_at(:actions, :reason, :idempotency_key)
          batch = ActionBatch.request!(connection: context.connection, actions:, reason:, idempotency_key:)
          metadata[:batch_id] = batch.id
          ActionBatch.payload(batch, context:)
        end
      end

    end
  end
end
