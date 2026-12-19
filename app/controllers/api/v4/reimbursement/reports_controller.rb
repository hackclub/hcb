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
            reports = @event.reimbursement_reports
            reports = reports.visible unless params[:show_hidden_reports] == "true"
            reports = reports.order(created_at: :desc)
          else
            user = params[:user_id] ? User.find_by_public_id!(params[:user_id]) : current_user
            raise Authz::Forbidden unless user == current_user || current_user&.admin?

            skip_verify_authorized!
            reports = user.reimbursement_reports.order(created_at: :desc)
          end

          @reports = paginate_cursor(reports.to_a, &:public_id)
        end

        def show
          authorize! @report
        end

        def create
          @event = Event.find_by_public_id!(params.dig(:reimbursement_report, :organization_id))

          report_params = params.fetch(:reimbursement_report, {}).permit(
            :name,
            :invite_message,
            :maximum_amount_cents
          )

          reimbursee = current_user
          organizer = OrganizerPosition.role_at_least?(current_user, @event, :member)
          @report = @event.reimbursement_reports.build(
            report_params.merge(
              user: reimbursee,
              inviter: organizer ? current_user : nil,
              currency: reimbursee.payout_method&.currency || "USD"
            )
          )

          authorize! @report

          @report.save!

          render :show, status: :created
        end

        def update
          authorize! @report

          update_params = params.require(:reimbursement_report).permit(
            :name,
            :maximum_amount_cents,
            :organization_id,
            :reviewer_id
          )

          if update_params[:organization_id]
            @report.event = Event.find_by_public_id!(update_params.delete(:organization_id))
            authorize! @report, to: :change_event?
          end

          if update_params[:reviewer_id]
            authorize! @report, to: :set_reviewer?
            @report.reviewer = User.find_by_public_id!(update_params.delete(:reviewer_id))
          end

          if update_params.key?(:maximum_amount_cents)
            authorize! @report, to: :set_maximum_amount?
          end

          @report.update!(update_params)

          render :show
        end

        def destroy
          authorize! @report
          @report.destroy!
          render json: { message: "Reimbursement report successfully deleted" }, status: :ok
        end

        def submit
          authorize! @report

          @report.mark_submitted!
          render :show
        rescue AASM::InvalidTransition => e
          render json: { error: e.message }, status: :unprocessable_entity
        end

        def draft
          authorize! @report

          @report.mark_draft!
          render :show
        rescue AASM::InvalidTransition => e
          render json: { error: e.message }, status: :unprocessable_entity
        end

        private

        def set_report
          @report = ::Reimbursement::Report.find_by_public_id!(params[:id])
        end

      end
    end
  end
end
