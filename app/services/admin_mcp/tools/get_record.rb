# frozen_string_literal: true

module AdminMcp
  module Tools
    class GetRecord < BaseTool
      tool_name "get_record"
      description "Read one HCB dashboard record and its decision context."
      input_schema(
        properties: CONTEXT_PROPERTIES.merge(record_type: { type: "string", enum: Records::TYPES.keys }, id: RECORD_ID),
        required: %w[record_type id]
      )

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          record = Records.find!(arguments.fetch(:record_type), arguments.fetch(:id))
          raise ActiveRecord::RecordNotFound unless Records.readable?(record, context:)

          RecordSerializer.serialize_detail(record, context:)
        end
      end

    end
  end
end
