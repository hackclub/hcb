# frozen_string_literal: true

class OrganizerPosition
  module Spending
    module AllowancesHelper
      def sorted_spending_items(control)
        spending_items = []
        spending_items.concat(control.transactions) unless params[:filter] == "allowances"
        spending_items.concat(control.allowances.includes(:authorized_by)) unless params[:filter] == "transactions"
        spending_items.sort_by { |item| item.is_a?(Ledger::Item) ? item.datetime : item.created_at }.reverse!
      end

    end
  end

end
