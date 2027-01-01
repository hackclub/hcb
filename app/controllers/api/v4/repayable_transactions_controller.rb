# frozen_string_literal: true

module Api
  module V4
    # The organization's expenses that a repayment transfer to it can repay:
    # the web's repayment picker. Send one's id as `repaid_transaction_id`
    # when making a repayment transfer.
    class RepayableTransactionsController < ApplicationController
      include SetEvent

      before_action :set_api_event

      def index
        # Unlike the web picker, the viewer must also be able to see the
        # ledger: elsewhere the API hides repaid transactions from anyone who
        # can't.
        authorize! @event, to: :show_in_v4?
        authorize! Disbursement.new(destination_event: @event), to: :repay?

        limit = pagination_limit
        items = Repayment.unrepaid_ledger_items(@event).where.associated(:hcb_code).order(datetime: :desc, id: :desc)
        @total_count = items.unscope(:order).count

        if params[:after].present?
          cursor = items.find_by(id: ledger_items_for_transaction_ids(params[:after]).select(:id))
          raise ArgumentError, "After parameter '#{params[:after]}' not found" if cursor.nil?

          items = items.where("(ledger_items.datetime, ledger_items.id) < (?, ?)", cursor.datetime, cursor.id)
        end

        page = items.includes(:hcb_code).limit(limit + 1).to_a
        @has_more = page.size > limit
        page = page.first(limit)

        unrepaid_cents = Repayment.unrepaid_cents_by_item(page)
        @unrepaid_cents_by_hcb_code_id = page.to_h { |item| [item.hcb_code.id, unrepaid_cents[item.id]] }
        @transactions = resolve_engines(page.map(&:hcb_code))
      end

      require_oauth2_scope "ledgers:read", :index

    end
  end
end
