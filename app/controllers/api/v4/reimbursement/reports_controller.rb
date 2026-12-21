# frozen_string_literal: true

module Api
  module V4
    module Reimbursement
      class ReportsController < ApplicationController
        before_action :set_report, only: [:show, :update, :destroy, :submit, :draft]

        def index
          if params[:organization_id]
            @event = Event.find_by_public_id!(params[:organization_id])
            authorize! @event, to: :show_in_v4?
            reports = @event.reimbursement_reports.visible
          else
            # Someone else's reports need the token's admin:read scope, checked
            # before the lookup so user IDs can't be probed.
            if params[:user_id].present? && params[:user_id] != current_user.public_id
              raise Authz::Forbidden unless can_admin?(:read)

              user = User.find_by_public_id!(params[:user_id])
            else
              user = current_user
            end

            skip_verify_authorized!
            reports = user.reimbursement_reports
          end

          reports = reports.includes(:user, :event, :reviewer, :payout_holding).order(created_at: :desc)

          @reports = paginate_cursor(reports.to_a, &:public_id)
        end

        require_oauth2_scope "reimbursements:read", :index

        def show
          authorize! @report
        end

        require_oauth2_scope "reimbursements:read", :show

        def create
          @event = Event.find_by_public_id!(params.dig(:reimbursement_report, :organization_id))

          report_params = params.fetch(:reimbursement_report, {}).permit(
            :name,
            :invite_message,
            :maximum_amount_cents
          )

          reimbursee = current_user
          # The same rule as the web: the team (and staff, by token scope) file
          # reports as their inviter; anyone else comes through the public form.
          organizer = allowed_to?(:record_as_inviter?, @event)
          @report = @event.reimbursement_reports.build(
            report_params.merge(
              user: reimbursee,
              inviter: organizer ? current_user : nil,
              currency: reimbursee.default_payout_method&.currency || "USD"
            )
          )

          authorize! @report

          @report.save!

          render :show, status: :created
        end

        require_oauth2_scope "reimbursements:write", :create

        def update
          authorize! @report

          update_params = params.require(:reimbursement_report).permit(
            :name,
            :maximum_amount_cents,
            :organization_id,
            :reviewer_id
          )

          # `key?`, not truthiness: a null must go through the same checks.
          if update_params.key?(:organization_id)
            @report.event = Event.find_by_public_id!(update_params.delete(:organization_id))
            authorize! @report, to: :change_event?
          end

          if update_params.key?(:reviewer_id)
            authorize! @report, to: :set_reviewer?
            reviewer_id = update_params.delete(:reviewer_id)
            @report.reviewer = reviewer_id.present? ? User.find_by_public_id!(reviewer_id) : nil
          end

          if update_params.key?(:maximum_amount_cents)
            authorize! @report, to: :set_maximum_amount?
          end

          ActiveRecord::Base.transaction do
            @report.update!(update_params)

            # The old organization's approvals don't carry over to the new one.
            # Same reset as the web's Reimbursement::ReportsController#update.
            if @report.event_id_previously_changed?
              PaperTrail.request(whodunnit: nil) do
                @report.expenses.update(aasm_state: :pending)
              end
            end
          end

          render :show
        end

        require_oauth2_scope "reimbursements:write", :update

        def destroy
          authorize! @report
          @report.destroy!
          render json: { message: "Reimbursement report successfully deleted" }, status: :ok
        end

        require_oauth2_scope "reimbursements:write", :destroy

        def submit
          authorize! @report

          # Same reviewer rule as the web's Reimbursement::ReportsController#submit:
          # someone who can't pick the reviewer as a manager names one here, and
          # must when the organization requires it.
          if @report.reviewer_selectable? && !allowed_to?(:skip_choosing_reviewer?, @report) && @report.reviewer.blank? &&
             (@report.assigned_reviewer_required? || params[:reviewer_id].present?)
            return render_invalid_operation("This organization requires a reviewer; pass reviewer_id.") if params[:reviewer_id].blank?

            reviewer = User.find_by_public_id!(params[:reviewer_id])
            return render_invalid_operation("The selected reviewer is not eligible for this report.") unless @report.eligible_reviewers.exists?(reviewer.id)

            @report.reviewer = reviewer
          end

          unless @report.mark_submitted!
            return render_invalid_operation(*(@report.errors.full_messages.presence || ["This report could not be submitted."]))
          end

          render :show
        rescue AASM::InvalidTransition
          render_invalid_operation("This report can't be submitted yet. It needs a payout method, an organization with enough funds, and an amount, category and receipt on every expense.")
        end

        require_oauth2_scope "reimbursements:write", :submit

        def draft
          authorize! @report

          unless @report.mark_draft!
            return render_invalid_operation(*(@report.errors.full_messages.presence || ["This report could not be marked as a draft."]))
          end

          render :show
        rescue AASM::InvalidTransition
          render_invalid_operation("This report can't be marked as a draft.")
        end

        require_oauth2_scope "reimbursements:write", :draft

        private

        def set_report
          @report = ::Reimbursement::Report.find_by_public_id!(params[:id])
        end

        def render_invalid_operation(*messages)
          render json: { error: "invalid_operation", messages: }, status: :bad_request
        end

      end
    end
  end
end
