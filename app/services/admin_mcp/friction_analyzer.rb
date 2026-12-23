# frozen_string_literal: true

module AdminMcp
  module FrictionAnalyzer
    WINDOW = 30.days
    MAX_CALLS = 1000
    UNTRUSTED_FIELDS = %w[intent goal missing_capability workaround_attempted arguments_redacted].freeze

    module_function

    def recent(scope)
      scope.where(created_at: WINDOW.ago..Time.current).reorder(created_at: :desc, id: :desc).limit(MAX_CALLS)
    end

    def analyze(scope)
      calls = scope.to_a.sort_by { |call| call_order(call) }
      sequences = calls.select { |call| call.sequence_id.present? }.group_by { |call| [call.connection_id, call.sequence_id] }
      errors = calls.select(&:error?)
      codes = errors.filter_map(&:error_code).tally
      previous = {}
      latest_success = {}
      retries = calls.count do |call|
        tool = [call.connection_id, call.tool_name]
        latest_success[tool] = call if call.ok?
        key = [*tool, call.arguments_redacted]
        last = previous[key]
        previous[key] = call.created_at
        last && call.created_at - last <= 60
      end
      {
        total_calls: calls.size, error_count: errors.size,
        error_rate_pct: calls.empty? ? 0.0 : (100.0 * errors.size / calls.size).round(1),
        top_error_codes: codes.sort_by { |code, count| [-count, code] }.first(5).to_h,
        retries:,
        abandoned_attempts: sequences.values.count do |sequence|
          last = sequence.last
          success = latest_success[[last.connection_id, last.tool_name]]
          last.error? && (!success || (call_order(success) <=> call_order(last)).negative?)
        end,
        long_chains: sequences.filter_map do |(connection_id, sequence_id), sequence|
          { connection_id:, sequence_id:, call_count: sequence.size } if sequence.size >= 10
        end,
      }
    end

    def call_order(call)
      [call.created_at, call.id]
    end

    def capability_gap(call)
      return unless call.metadata["capability_gap"]

      { log_id: call.id }.merge(call.metadata.slice("goal", "missing_capability", "workaround_attempted"))
    end

  end
end
