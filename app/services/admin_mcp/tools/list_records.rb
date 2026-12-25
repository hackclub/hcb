# frozen_string_literal: true

module AdminMcp
  module Tools
    class ListRecords < BaseTool
      tool_name "list_records"
      description "Search and page through HCB dashboard records you can read."
      input_schema(
        properties: CONTEXT_PROPERTIES.merge(
          record_type: { type: "string", enum: Records::TYPES.keys },
          query: { type: "string" }, event_id: RECORD_ID,
          status: { type: "string" }, limit: { type: "integer", minimum: 1, maximum: 100 },
          expand: { type: "boolean", default: false, description: "Return get_record details instead of summaries (at most 20 per page)." },
          offset: { type: "integer", minimum: 0 }
        ),
        required: ["record_type"]
      )

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          type, query, event_id, status = arguments.values_at(:record_type, :query, :event_id, :status)
          if event_id && !Records.readable?(Records.find!("event", event_id), context:)
            raise ActiveRecord::RecordNotFound
          end

          expand = arguments.fetch(:expand, false)
          raise ArgumentError unless [true, false].include?(expand)

          limit = arguments.fetch(:limit, 25).clamp(1, expand ? 20 : 100)
          serialize = expand ? :serialize_detail : :serialize_summary
          offset = [arguments.fetch(:offset, 0), 0].max
          relation = Records.relation(type, query:, event_id:, status:, context:)
          relation = relation.includes(:event, :source_event, :requested_by, :fulfilled_by) if expand && type == "disbursement"
          page = []
          total = 0
          relation.find_each(order: :desc) do |record|
            next unless Records.readable?(record, context:)

            page << record if total >= offset && page.size < limit
            total += 1
          end
          next_offset = offset + page.size if offset + page.size < total
          options = { context: }
          if expand && type == "disbursement"
            options[:expansion] = RecordSerializer.expand_disbursements(page, context:)
          end

          {
            records: page.map { |record| RecordSerializer.public_send(serialize, record, **options) },
            total_count: total, returned_count: page.size, truncated: next_offset.present?, next_offset:,
            how_to_get_rest: ("Call list_records with the same filters#{' and expand: true' if expand} and offset: #{next_offset}." if next_offset)
          }
        end
      end

    end
  end
end
