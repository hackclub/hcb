# frozen_string_literal: true

module Api
  module V4
    class CheckDepositsController < ApplicationController
      include SetEvent

      before_action :set_api_event, only: [:index, :create]

      def index
        authorize! @event, to: :index_in_v4?
        @check_deposits = @event.check_deposits.includes(created_by: { profile_picture_attachment: :blob }).with_attached_front.with_attached_back.order(created_at: :desc)

        render :index, status: :ok
      end

      def show
        @check_deposit = CheckDeposit.find_by_public_id!(params[:id])
        authorize! @check_deposit

        render :show, status: :ok
      end

      def create
        check_deposit_params = params.permit(:front, :back, :amount_cents).merge(created_by: current_user)

        @check_deposit = @event.check_deposits.build(check_deposit_params)

        authorize! @check_deposit

        @check_deposit.save!

        render :show, status: :created
      end

    end
  end
end
