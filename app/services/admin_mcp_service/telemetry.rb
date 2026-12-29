# frozen_string_literal: true

module AdminMcpService
  # L1–L4 structured telemetry & friction logging.
  # Captures tool sequences (via session_trace_id), durations, record counts, errors,
  # automatic retry detection (L2), agent-stated intent & capability gaps (L3), and
  # provides sanitized summaries so agents can safely analyze logs to propose server
  # improvements (L4) without exposing untrusted PII/credentials.
  module Telemetry
    SENSITIVE_ARG_KEYS = /password|token|secret|account_number|routing|ssn|tax_id|dob|birthday|content|memo/i

    module_function

    def instrument(context:, tool_name:, arguments: {}, intent: nil, operations: [])
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      sanitized_args = sanitize(arguments)
      is_retry = detect_retry?(context:, tool_name:, sanitized_args:)

      result = yield
      duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round

      status = infer_status(result)
      record_count = infer_record_count(result)
      gap_report = result.is_a?(Hash) ? result.delete(:_gap_report) : nil

      AdminMcp::ToolLog.create!(
        connection: context.connection,
        user: context.real_user,
        session_trace_id: context.session_trace_id,
        tool_name:,
        intent: intent.to_s.truncate(500).presence,
        operations: Array(operations),
        arguments_summary: sanitized_args,
        status:,
        duration_ms:,
        record_count:,
        is_retry:,
        gap_report:
      )

      result
    rescue => e
      duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
      AdminMcp::ToolLog.create!(
        connection: context.connection,
        user: context.real_user,
        session_trace_id: context.session_trace_id,
        tool_name:,
        intent: intent.to_s.truncate(500).presence,
        operations: Array(operations),
        arguments_summary: sanitized_args,
        status: e.is_a?(Errors::NotAuthorized) || e.is_a?(Errors::ProhibitedAction) || e.is_a?(Errors::ScopeDenied) ? "blocked" : "error",
        error_code: e.respond_to?(:code) ? e.code : e.class.name,
        error_message: e.message.to_s.truncate(500),
        duration_ms:,
        is_retry:
      )
      raise
    end

    def record_gap!(context:, what_was_needed:, workaround_used: nil, suggested_improvement: nil, intent: nil)
      AdminMcp::ToolLog.create!(
        connection: context.connection,
        user: context.real_user,
        session_trace_id: context.session_trace_id,
        tool_name: "report_gap",
        intent: intent.to_s.truncate(500).presence,
        status: "ok",
        gap_report: {
          what_was_needed: what_was_needed.to_s.truncate(1000),
          workaround_used: workaround_used.to_s.truncate(500).presence,
          suggested_improvement: suggested_improvement.to_s.truncate(1000).presence
        }.compact
      )
    end

    # Produces an aggregated friction report from logs (for L2/L4 & Grading Check #5).
    def friction_report(since: 7.days.ago)
      logs = AdminMcp::ToolLog.where("created_at >= ?", since)
      traces = logs.group(:connection_id, :session_trace_id).count
      # Silence after an error is a signal, never proof that someone gave up.
      last_calls = logs.select("DISTINCT ON (connection_id, session_trace_id) admin_mcp_tool_logs.*")
                       .reorder(:connection_id, :session_trace_id, created_at: :desc, id: :desc)
      stalled = last_calls.filter_map do |log|
        next unless log.status.in?(%w[error blocked]) && log.created_at < 30.minutes.ago

        { connection_id: log.connection_id, session_trace_id: log.session_trace_id, last_attempt: log.created_at.iso8601 }
      end
      abandoned = logs.where("gap_report ->> 'abandoned' = 'true'").pluck(:connection_id, :session_trace_id).uniq
      long_chains = traces.select { |_, count| count >= 6 }

      {
        window_since: since.iso8601,
        total_calls: logs.count,
        by_tool: logs.group(:tool_name).count,
        by_status: logs.group(:status).count,
        error_breakdown: logs.errors.group(:error_code, :error_message).count.map { |(code, msg), c| { code:, message: msg, count: c } },
        retry_count: logs.retries.count,
        abandoned_attempts: abandoned.map { |connection_id, session_trace_id| { connection_id:, session_trace_id: } },
        stalled_attempts: stalled,
        long_call_chains: long_chains.map { |(connection_id, session_trace_id), count| { connection_id:, session_trace_id:, call_count: count } },
        avg_duration_ms_by_tool: logs.group(:tool_name).average(:duration_ms).transform_values { |v| v&.round(1) },
        reported_gaps: logs.with_gaps.order(created_at: :desc).limit(20).pluck(:id, :intent, :gap_report, :created_at).map do |id, intent, gap, ts|
          { id:, intent:, gap:, created_at: ts.iso8601 }
        end
      }
    end

    def detect_retry?(context:, tool_name:, sanitized_args:)
      recent = AdminMcp::ToolLog
               .where(connection: context.connection, session_trace_id: context.session_trace_id, tool_name:)
               .where("created_at >= ?", 2.minutes.ago)
               .order(created_at: :desc)
               .first
      return false unless recent

      recent.status.in?(%w[error blocked]) || recent.arguments_summary == sanitized_args
    rescue
      false
    end

    def sanitize(obj)
      case obj
      when Hash
        obj.each_with_object({}) do |(k, v), out|
          out[k.to_s] = k.to_s.match?(SENSITIVE_ARG_KEYS) ? "[REDACTED]" : sanitize(v)
        end
      when Array
        obj.first(10).map { |v| sanitize(v) }
      when String
        obj.truncate(160)
      else
        obj
      end
    end

    def infer_status(result)
      return "ok" unless result.is_a?(Hash)

      case (result[:status] || result["status"]).to_s
      when "approval_required" then "approval_required"
      when "blocked" then "blocked"
      when "failed" then "error"
      else "ok"
      end
    end

    def infer_record_count(result)
      return nil unless result.is_a?(Hash)

      if result[:results].is_a?(Array)
        result[:results].sum do |r|
          d = r[:data] || {}
          if d[:records].is_a?(Array) then d[:records].size
          elsif d[:rows].is_a?(Array) then d[:rows].size
          elsif d[:found] then 1
          else 0
          end
        end
      elsif result[:steps].is_a?(Array)
        result[:steps].size
      end
    end
  end
end
