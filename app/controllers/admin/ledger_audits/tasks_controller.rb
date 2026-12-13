# frozen_string_literal: true

module Admin
  module LedgerAudits
    class TasksController < AdminController
      def index
        @tasks = Admin::LedgerAudit::Task.flagged.page(params[:page]).per(safe_per(25))
      end

      def show
        @task = Admin::LedgerAudit::Task.find(params[:id])
        @ledger_audit = @task.admin_ledger_audit

        # With the admin redesign, an audit's tasks open in its popover, which only needs the frame.
        render(layout: !(admin_sidebar_layout? && turbo_frame_request?))
      end

      def reviewed
        @task = Admin::LedgerAudit::Task.find(params[:task_id])
        @pending = @task.status == "pending"
        @task.update(status: "reviewed", reviewer: current_user)
        redirect_after_task_review
      end

      def flagged
        @task = Admin::LedgerAudit::Task.find(params[:task_id])
        @pending = @task.status == "pending"
        @task.update(status: "flagged", reviewer: current_user)
        redirect_after_task_review
      end

      def create
        # TODO: rework this to use ledger items entirely
        hcb_code = Ledger::Item.find(params[:ledger_item]).hcb_code
        if Admin::LedgerAudit::Task.where(hcb_code:, status: "flagged").none?
          @task = Admin::LedgerAudit::Task.create(hcb_code:, status: "flagged", reviewer: current_user)
          if @task.save
            flash[:success] = "Transaction flagged, thanks."
          else
            flash[:error] = "Failed to flag this HCB code."
          end
        else
          flash[:success] = "This transaction has already flagged, thanks."
        end

        redirect_to hcb_code
      end

      private

      # Back to the audit for its next task. Tasks flagged by hand from a
      # transaction (#create) have no audit, so they go back to the flagged list.
      def redirect_after_task_review
        audit = @task.admin_ledger_audit
        return redirect_to(audit) if audit && (@pending || turbo_frame_request?)

        redirect_to admin_ledger_audits_tasks_path
      end

    end
  end
end
