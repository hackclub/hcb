# frozen_string_literal: true

class OrganizerPosition
  module Spending
    module AllowancesHelper
      SPENDING_ITEMS_PER_PAGE = 50

      # Allowances and transactions live in different tables, so a page is merged
      # in Ruby. Each side contributes only its newest `page * per` rows, which is
      # enough to fill any page without loading every item the control has.
      def paginated_spending_items(control, page:, per: safe_per(SPENDING_ITEMS_PER_PAGE))
        page = [page.to_i, 1].max
        sources = spending_item_sources(control)
        items = sort_spending_items(sources.flat_map { |source| source.limit(page * per).to_a })
        Kaminari.paginate_array(items.slice((page - 1) * per, per) || [], total_count: sources.sum(&:count)).page(page).per(per)
      end

      def sorted_spending_items(control)
        sort_spending_items(spending_item_sources(control).flat_map(&:to_a))
      end

      private

      def spending_item_sources(control)
        sources = []
        sources << control.transactions.reorder(datetime: :desc) unless params[:filter] == "allowances"
        sources << control.allowances.includes(:authorized_by).order(created_at: :desc) unless params[:filter] == "transactions"
        sources
      end

      def sort_spending_items(items)
        items.sort_by { |item| item.is_a?(Ledger::Item) ? item.datetime : item.created_at }.reverse!
      end

    end
  end

end
