# frozen_string_literal: true

module Api
  module V4
    class DisbursementsController < ApplicationController
      include SetEvent

      before_action :set_api_event, only: [:create]

      def create
        @source_event = @event
        @destination_event = Event.find_by_public_id(params[:to_organization_id]) || Event.friendly.find(params[:to_organization_id])
        @disbursement = Disbursement.new(destination_event: @destination_event, source_event: @source_event)

        authorize! @disbursement

        # Plain transfers stay the default so existing clients don't change.
        transfer_type = params[:transfer_type].presence || "transfer"

        if transfer_type == "repayment"
          authorize! @disbursement, to: :repay?

          # Leaving the id out is the service's error ("Choose the transactions
          # you're repaying"). An id that's given but isn't one of the
          # destination's unrepaid expenses gets the same error whether it's
          # made up, already repaid or from another organization, so it
          # doesn't reveal what exists elsewhere. Same as the web.
          if params[:repaid_transaction_id].present?
            repaid_hcb_code = HcbCode.find_by_public_id(params[:repaid_transaction_id])
            repaid_ledger_item = Repayment.unrepaid_ledger_items(@destination_event).find_by(id: repaid_hcb_code.ledger_item_id) if repaid_hcb_code&.ledger_item_id
            raise DisbursementService::Create::UserError, "That transaction can no longer be repaid." if repaid_ledger_item.nil?
          end
        end

        @disbursement = DisbursementService::Create.new(
          source_event_id: @source_event.id,
          destination_event_id: @destination_event.id,
          name: params[:name],
          amount: Money.from_cents(params[:amount_cents]),
          requested_by_id: current_user.id,
          fronted: Disbursement.frontable?(source_event: @source_event, destination_event: @destination_event, requested_by: current_user),
          transfer_type:,
          repaid_ledger_item_ids: Array(repaid_ledger_item&.id),
          # Only used by payments; the service checks it against the categories organizers can pick.
          payment_category_slug: params[:payment_category_slug].presence,
          # Repayments and payments categorize both sides deliberately, so they're manual.
          category_assignment_strategy: transfer_type == "transfer" ? "automatic" : "manual"
        ).run

        render :show, status: :created, location: api_v4_transaction_path(@disbursement)
      end

      require_oauth2_scope "transfers:write", :create

    end
  end
end
