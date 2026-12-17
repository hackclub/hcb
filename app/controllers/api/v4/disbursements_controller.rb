# frozen_string_literal: true

module Api
  module V4
    class DisbursementsController < ApplicationController
      include SetEvent

      before_action :set_api_event, only: [:create]

      def show
        @disbursement = authorize! Disbursement.find_by_public_id!(params[:id]), to: :show_in_v4?
      end

      require_oauth2_scope "transactions:read", :show

      def create
        @source_event = @event
        @destination_event = Event.find_by_public_id(params[:to_organization_id]) || Event.friendly.find(params[:to_organization_id])
        @disbursement = Disbursement.new(destination_event: @destination_event, source_event: @source_event)

        authorize! @disbursement

        @disbursement = DisbursementService::Create.new(
          source_event_id: @source_event.id,
          destination_event_id: @destination_event.id,
          name: params[:name],
          amount: Money.from_cents(params[:amount_cents]),
          requested_by_id: current_user.id,
          fronted: Disbursement.frontable?(source_event: @source_event, destination_event: @destination_event, requested_by: current_user),
          # The API only makes internal transfers for now.
          transfer_type: "transfer",
          category_assignment_strategy: "automatic"
        ).run

        render :show, status: :created, location: api_v4_disbursement_path(@disbursement.public_id)
      end

      require_oauth2_scope "transfers:write", :create

    end
  end
end
