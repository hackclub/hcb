# frozen_string_literal: true

module Api
  module V4
    class DisbursementsController < ApplicationController
      include SetEvent

      before_action :set_api_event, only: [:create, :create_repayments]
      before_action :set_transfer, only: [:create, :create_repayments]

      def create
        # Plain transfers stay the default so existing clients don't change.
        transfer_type = params[:transfer_type].presence || "transfer"

        @disbursement = if transfer_type == "repayment"
                          # Repaying several transactions makes a transfer for each, so that's `transfers/repayments`.
                          repay!(Array(params[:repaid_transaction_id].presence)).sole
                        else
                          DisbursementService::Create.new(
                            **create_args,
                            amount: Money.from_cents(params[:amount_cents]),
                            transfer_type:,
                            # Only used by payments; the service checks it against the categories organizers can pick.
                            payment_category_slug: params[:payment_category_slug].presence,
                            # Payments categorize both sides deliberately, so they're manual.
                            category_assignment_strategy: transfer_type == "transfer" ? "automatic" : "manual"
                          ).run
                        end

        render :show, status: :created, location: api_v4_transaction_path(@disbursement)
      end

      require_oauth2_scope "transfers:write", :create

      # Repays several of the recipient's transactions at once, as on the web:
      # a transfer for each, repaying what's left of it.
      def create_repayments
        @disbursements = repay!(Array(params[:repaid_transaction_ids]).compact_blank.uniq)

        render :create_repayments, status: :created
      end

      require_oauth2_scope "transfers:write", :create_repayments

      private

      def set_transfer
        @source_event = @event
        @destination_event = Event.find_by_public_id(params[:to_organization_id]) || Event.friendly.find(params[:to_organization_id])
        @disbursement = Disbursement.new(destination_event: @destination_event, source_event: @source_event)

        authorize! @disbursement, to: :create?
      end

      # What every transfer made here is given. `amount` is left to each action.
      def create_args
        {
          source_event_id: @source_event.id,
          destination_event_id: @destination_event.id,
          name: params[:name],
          requested_by_id: current_user.id,
          fronted: Disbursement.frontable?(source_event: @source_event, destination_event: @destination_event, requested_by: current_user)
        }
      end

      # Repays the recipient's transactions with these ids. `amount_cents`
      # defaults to what's left of them, and must be that total when there's
      # more than one. `name` defaults to "Repaying <memo>".
      def repay!(ids)
        authorize! @disbursement, to: :repay?

        # Leaving the ids out is the service's error ("Choose the transaction
        # you're repaying"). An id that's given but isn't one of the
        # recipient's unrepaid expenses gets the same error whether it's made
        # up, already repaid or from another organization, so it doesn't
        # reveal what exists elsewhere. Same as the web.
        repaid = Repayment.unrepaid_ledger_items(@destination_event).where(id: ledger_items_for_transaction_ids(ids).select(:id)).to_a
        if repaid.size != ids.size
          raise DisbursementService::Create::UserError, ids.one? ? "That transaction can no longer be repaid." : "One or more of those transactions can no longer be repaid."
        end

        amount_cents = params[:amount_cents].presence || Repayment.unrepaid_cents_by_item(repaid).values.sum

        DisbursementService::CreateRepayments.new(
          repaid_ledger_items: repaid,
          skip_balance_check: allowed_to?(:skip_balance_check?, @disbursement),
          **create_args,
          name: params[:name].presence || ("Repaying #{repaid.sole.memo}".truncate(60) if repaid.one?), # the name field's limit
          amount: Money.from_cents(amount_cents),
          # Repayments take the repaid transaction's category on both sides.
          category_assignment_strategy: "manual"
        ).run
      end

    end
  end
end
