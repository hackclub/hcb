# frozen_string_literal: true

module AdminMcp
  module FrictionAnalyzer
    WINDOW = 30.days
    MAX_CALLS = 1000
    UNTRUSTED_FIELDS = %w[tool_name intent goal missing_capability workaround_attempted arguments_redacted].freeze

    module_function

    def recent(scope)
      scope.where(created_at: WINDOW.ago..Time.current).reorder(created_at: :desc, id: :desc).limit(MAX_CALLS)
    end

    def analyze(scope)
      calls = scope.to_a.sort_by { |call| call_order(call) }
      sequences = calls.select { |call| call.sequence_id.present? }.group_by { |call| [call.connection_id, call.sequence_id] }
      errors = calls.select(&:error?)
      batch_ids = calls.filter_map { |call| call.metadata["batch_id"] if call.ok? && call.tool_name == "request_actions" }
      pending_batches = ApprovalBatch.action.pending.where(id: batch_ids, connection_id: calls.map(&:connection_id).uniq).count
      codes = errors.filter_map(&:error_code).tally
      previous = {}
      recovered_unsequenced = 0
      retries = calls.count do |call|
        key = [call.connection_id, call.sequence_id.presence]
        last = previous[key]
        previous[key] = call
        retrying = last&.error? && last.tool_name == call.tool_name && call.created_at - last.created_at <= 60 && same_operation?(last, call)
        recovered_unsequenced += 1 if retrying && key.last.nil?
        retrying
      end
      {
        total_calls: calls.size, error_count: errors.size,
        error_rate_pct: calls.empty? ? 0.0 : (100.0 * errors.size / calls.size).round(1),
        top_error_codes: codes.sort_by { |code, count| [-count, code] }.first(5).to_h,
        retries:,
        abandoned_attempts: sequences.values.count { |sequence| sequence.last.error? } + pending_batches +
          errors.count { |call| call.sequence_id.blank? } - recovered_unsequenced,
        pending_action_batches: pending_batches,
        long_chains: sequences.filter_map do |(connection_id, sequence_id), sequence|
          { connection_id:, sequence_id:, call_count: sequence.size } if sequence.size >= 10
        end,
      }
    end

    def call_order(call)
      [call.created_at, call.id]
    end

    def same_operation?(first, second)
      return false if first.tool_name == "json_rpc" && !(first.metadata["protocol_fingerprint"] && second.metadata["protocol_fingerprint"])

      fingerprint = first.metadata["arguments_fingerprint"]
      other = second.metadata["arguments_fingerprint"]
      return fingerprint == other if fingerprint || other

      arguments = first.arguments_redacted.except("intent", "sequence_id")
      !arguments.to_json.include?("[REDACTED]") && arguments == second.arguments_redacted.except("intent", "sequence_id")
    end

    def capability_gap(call)
      return unless call.metadata["capability_gap"]

      { log_id: call.id }.merge(call.metadata.slice("goal", "missing_capability", "workaround_attempted"))
    end

  end
end
