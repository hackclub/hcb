# frozen_string_literal: true

module AdminMcp
  class RequestsController < BaseController
    before_action :set_request, only: [:show, :approve, :reject, :undo]

    def index
      @filter = params[:filter].presence_in(%w[pending completed failed rejected undone]) || "all"
      scope = case @filter
              when "pending" then visible_requests.awaiting_review.order(:expires_at, :id)
              when "failed" then visible_requests.where(status: %w[failed partially_failed])
              when "all" then visible_requests
              else visible_requests.where(status: @filter)
              end
      @page = [params[:page].to_i, 1].max
      @requests = scope.recent.order(id: :desc).offset((@page - 1) * 25).limit(26).to_a
      @more = @requests.length > 25
      @requests.pop if @more
    end

    # A4, A5, A6, A7, A8, A9, A10, A11, A16: Standalone HCB approval & audit page.
    def show
      executor = AdminMcpService::ActionExecutor.new
      @can_approve = @request.actionable? && executor.approver_can_approve_request?(@request, approver: current_user)
      @drift_report = executor.live_drift_report(@request, viewer: current_user).index_by { |d| d[:step_id] }
      @can_reject = @can_approve || @request.requester_id == current_user.id
      @stale = @drift_report.values.any? { |d| d[:changed_target] }
      @any_drifted = @drift_report.values.any? { |d| d[:diffs].except("updated_at").any? }
    end

    # A3, A10, A11: Approve exact request as written and execute through HCB's real checks.
    def approve
      executor = AdminMcpService::ActionExecutor.new

      unless @request.actionable?
        return redirect_to admin_mcp_request_path(@request), flash: { error: "This request is no longer pending (#{@request.status})." }
      end

      if @request.high_risk? && params[:confirm_high_risk] != "1"
        return redirect_to admin_mcp_request_path(@request), flash: { error: "High-risk requests require checking the verification box before approving." }
      end

      unless executor.approver_can_approve_request?(@request, approver: current_user)
        return redirect_to admin_mcp_request_path(@request), flash: { error: "You do not have permission in HCB to approve one or more actions in this request." }
      end

      note = params[:decision_note].to_s.strip.presence
      executor.execute_request!(@request, approver: current_user, decision_note: note)

      msg = case @request.status
            when "completed" then "Approved. All requested actions are complete."
            when "partially_failed" then "Approved, but some steps failed or were skipped. See per-step outcomes below."
            else "Approved, but execution failed. See error details below."
            end

      redirect_to admin_mcp_request_path(@request), notice: msg
    rescue AdminMcpService::Errors::BaseError => e
      redirect_to admin_mcp_request_path(@request), flash: { error: e.message }
    end

    # A11, A12: Reject as written with reason so agent knows why and can submit a revised request.
    def reject
      @request.with_lock do
        unless @request.actionable? && (@request.requester_id == current_user.id ||
            AdminMcpService::ActionExecutor.new.approver_can_approve_request?(@request, approver: current_user))
          raise AdminMcpService::Errors::NotAuthorized, "You cannot reject this request."
        end

        @request.update!(
          status: "rejected",
          approver: current_user,
          rejected_at: Time.current,
          decision_note: params[:decision_note].to_s.strip.presence || "Rejected by #{current_user.name}"
        )
      end

      redirect_to admin_mcp_request_path(@request), notice: "Request rejected. The agent can see your reason."
    rescue AdminMcpService::Errors::BaseError => e
      redirect_to admin_mcp_request_path(@request), flash: { error: e.message }
    end

    # A16: 1-click Undo for completed internal & reversible actions.
    def undo
      unless @request.undoable?
        return redirect_to admin_mcp_request_path(@request), flash: { error: "This request cannot be undone." }
      end

      AdminMcpService::ActionExecutor.new.undo_request!(@request, actor: current_user)
      redirect_to admin_mcp_request_path(@request), notice: "Reversible changes have been undone."
    rescue AdminMcpService::Errors::BaseError => e
      redirect_to admin_mcp_request_path(@request), flash: { error: e.message }
    end

    private

    def set_request
      @request = AdminMcp::Request.includes(:connection, :requester, :approver).find_by!(request_uid: params[:request_uid])

      # Only the requester, staff, or someone who could approve the request (A3) may view it.
      can_view = @request.requester_id == current_user.id ||
                 current_user.auditor? ||
                 AdminMcpService::ActionExecutor.new.approver_can_approve_request?(@request, approver: current_user)

      unless can_view
        redirect_to root_path, flash: { error: "You do not have permission to view that MCP request." }
      end
    end

  end
end
