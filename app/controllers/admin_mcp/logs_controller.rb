# frozen_string_literal: true

module AdminMcp
  class LogsController < BaseController
    # Reviewing a suggestion records a decision. It never runs text from the log.
    def review
      return head :forbidden unless current_user.admin?

      decision = params[:decision].to_s
      return head :unprocessable_entity unless %w[consider decline].include?(decision)

      log = AdminMcp::ToolLog.with_gaps.find(params[:id])
      log.with_lock do
        unless log.gap_report.key?("review")
          review = { decision:, reviewer_id: current_user.id, reviewed_at: Time.current.iso8601 }
          log.update!(gap_report: log.gap_report.merge("review" => review))
        end
      end
      redirect_to admin_mcp_logs_path, notice: "Review recorded. No changes were applied."
    end

    def index
      unless current_user.auditor?
        return redirect_to admin_mcp_root_path, flash: { error: "Usage telemetry logs are only visible to staff." }
      end

      @logs = AdminMcp::ToolLog.includes(:user, connection: [:user, :api_token]).recent.limit(100)
      @friction = AdminMcpService::Telemetry.friction_report(since: 7.days.ago)

      # Group calls into chronological trace timelines (newest trace first)
      @traces = @logs.group_by { |l| [l.user_id, l.connection_id, l.session_trace_id.presence || l.id] }.map do |(_, _, trace_id), items|
        ordered = items.sort_by(&:created_at)
        {
          trace_id:,
          logs: ordered,
          started_at: ordered.first.created_at,
          total_duration_ms: ordered.sum { |l| l.duration_ms.to_i },
          has_error: ordered.any? { |l| l.status == "error" },
          blocked: ordered.any? { |l| l.status == "blocked" },
          has_retry: ordered.any?(&:is_retry?),
          has_gap: ordered.any? { |l| l.gap_report.present? },
          primary_intent: ordered.filter_map { |log| log.intent.presence }.first,
          user: ordered.first.user,
          connection: ordered.first.connection
        }
      end.sort_by { |t| t[:started_at] }.reverse

      respond_to do |format|
        format.html
        format.json { render json: { friction_report: @friction, recent_logs: @logs.as_json } }
      end
    end

  end
end
