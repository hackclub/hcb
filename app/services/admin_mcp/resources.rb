# frozen_string_literal: true

module AdminMcp
  module Resources
    MIME_TYPE = "application/json"
    TRIAGE_URI = "hcb://triage"
    METRICS_URI = "hcb://metrics/summary"
    PENDING_MONEY_URI = "hcb://money-movement/pending"
    STATIC = [
      MCP::Resource.new(uri: TRIAGE_URI, name: "Triage queue", mime_type: MIME_TYPE),
      MCP::Resource.new(uri: METRICS_URI, name: "Dashboard metrics", mime_type: MIME_TYPE),
      MCP::Resource.new(uri: PENDING_MONEY_URI, name: "Pending money movement", mime_type: MIME_TYPE),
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
      when PENDING_MONEY_URI then pending_money(context)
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
        visible_user_count: visible_count(User.all, context),
        visible_disbursement_count: visible_count(Disbursement.all, context),
        pending_transfer_counts: {
          ach: visible_count(AchTransfer.pending, context),
          wire: visible_count(Wire.pending, context),
          wise: visible_count(WiseTransfer.pending, context),
          paypal: visible_count(PaypalTransfer.pending, context),
        },
      }
    end

    def pending_money(context)
      disbursements = Disbursement.pending.or(Disbursement.reviewing)
      visible_disbursements = pending_summaries(disbursements, context)
      disbursements_total_count = visible_count(disbursements, context)
      {
        ach_transfers: pending_summaries(AchTransfer.pending, context),
        wires: pending_summaries(Wire.pending, context),
        wise_transfers: pending_summaries(WiseTransfer.pending, context),
        paypal_transfers: pending_summaries(PaypalTransfer.pending, context),
        increase_checks: pending_summaries(IncreaseCheck.pending, context),
        check_deposits: pending_summaries(CheckDeposit.where(increase_status: %w[pending manual_submission_required submitted]), context),
        disbursements: visible_disbursements, disbursements_total_count:,
        disbursements_truncated: disbursements_total_count > visible_disbursements.size,
      }
    end

    def visible_count(relation, context)
      return relation.count if context.staff_read? && context.connection.scoped_records.blank?

      relation.find_each.count { |record| Records.readable?(record, context:) }
    end

    def pending_summaries(relation, context)
      relation.find_each(order: :desc).lazy.select { |record| Records.readable?(record, context:) }.first(20).map do |record|
        RecordSerializer.serialize_summary(record, context:)
      end
    end

    def authorized?(uri, context:)
      return true if STATIC.any? { |resource| resource.uri == uri }

      id = uri[/\Ahcb:\/\/events\/([a-zA-Z0-9_-]+)\z/, 1]
      id.present? && Records.readable?(Records.find!("event", id), context:)
    rescue ActiveRecord::RecordNotFound
      false
    end

    def event(id, context:)
      record = Records.find!("event", id)
      raise ActiveRecord::RecordNotFound unless Records.readable?(record, context:)

      RecordSerializer.serialize_detail(record, context:)
    end

  end
end
