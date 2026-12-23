# frozen_string_literal: true

module AdminMcp
  module Resources
    MIME_TYPE = "application/json"
    TRIAGE_URI = "hcb://triage"
    METRICS_URI = "hcb://metrics/summary"
    STATIC = [
      MCP::Resource.new(uri: TRIAGE_URI, name: "Triage queue", mime_type: MIME_TYPE),
      MCP::Resource.new(uri: METRICS_URI, name: "Dashboard metrics", mime_type: MIME_TYPE),
    ].freeze
    TEMPLATES = [
      MCP::ResourceTemplate.new(uri_template: "hcb://events/{id}", name: "Organization dashboard", mime_type: MIME_TYPE),
    ].freeze

    module_function

    def read(uri, context:)
      [{ uri:, mimeType: MIME_TYPE, text: snapshot(uri, context:).merge(snapshot_at: Time.current).to_json }]
    end

    def fingerprint(uri, context:)
      Digest::SHA256.hexdigest(snapshot(uri, context:).to_json)
    end

    def snapshot(uri, context:)
      case uri
      when TRIAGE_URI then Tools::TriageQueue.snapshot(context)
      when METRICS_URI then metrics(context)
      when /\Ahcb:\/\/events\/([a-zA-Z0-9_-]+)\z/ then event(Regexp.last_match(1), context:)
      else raise ActiveRecord::RecordNotFound
      end
    rescue ActiveRecord::RecordNotFound
      raise MCP::Server::ResourceNotFoundError, uri
    end

    def metrics(context)
      events = if context.staff_read? && context.connection.scoped_records.blank?
                 Event.count
               else
                 Event.find_each.count { |record| Records.readable?(record, context:) }
               end
      {
        visible_event_count: events,
        owned_pending_approval_count: context.connection.approval_batches.pending.count,
      }
    end

    def event(id, context:)
      record = Records.find!("event", id)
      raise ActiveRecord::RecordNotFound unless Records.readable?(record, context:)

      RecordSerializer.serialize_detail(record, context:)
    end

  end
end
