# frozen_string_literal: true

module Api
  module V4
    class OrganizerPositionsController < ApplicationController
      include SetEvent

      before_action :set_api_event, only: [:index]
      before_action :set_organizer_position, only: [:removal_request]

      def index
        authorize! @event, to: :show_in_v4?
        positions = @event.organizer_positions.includes(:user).order(created_at: :desc).to_a
        @organizer_positions = paginate_cursor(positions, &:public_id)
      end

      def removal_request
        authorize! @organizer_position, to: :can_request_removal?

        @deletion_request = @organizer_position.organizer_position_deletion_requests.build(
          submitted_by: current_user,
          reason: params.require(:reason)
        )

        unless allowed_to?(:create?, @deletion_request)
          return render json: { error: "invalid_operation", messages: ["There is already an open removal request for this team member."] }, status: :bad_request
        end

        @deletion_request.save!

        render json: { message: "Removal request submitted" }, status: :created
      end

      private

      def set_organizer_position
        @organizer_position = OrganizerPosition.find_by_public_id!(params[:id])
      end

    end
  end
end
