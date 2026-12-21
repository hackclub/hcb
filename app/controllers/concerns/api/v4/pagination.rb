# frozen_string_literal: true

module Api
  module V4
    module Pagination
      extend ActiveSupport::Concern

      included do
        private

        def pagination_limit
          limit = params[:limit]&.to_i || 25
          raise ArgumentError, "Limit is capped at 100. '#{params[:limit]}' is invalid." if limit > 100

          limit
        end

        def paginate_cursor(list, &block)
          limit = pagination_limit

          start_index = if params[:after]
                          index = list.index { |item| block.call(item) == params[:after] }
                          raise ArgumentError, "After parameter '#{params[:after]}' not found" if index.nil?

                          index + 1
                        else
                          0
                        end

          paged = Kaminari.paginate_array(list).page(1).per(limit).padding(start_index)
          @total_count = paged.total_count
          @has_more = paged.next_page.present?
          paged.to_a
        end

        # paginate_cursor for a relation, done in the database: only the page
        # is loaded. Records come back ordered by ID, newest first by default.
        def paginate_relation(relation, direction: :desc)
          limit = pagination_limit
          @total_count = relation.count

          page = relation.reorder(id: direction)

          if params[:after]
            cursor_id = relation.klass.find_by_public_id(params[:after])&.id
            raise ArgumentError, "After parameter '#{params[:after]}' not found" unless cursor_id && relation.exists?(id: cursor_id)

            id = relation.klass.arel_table[:id]
            page = page.where(direction == :desc ? id.lt(cursor_id) : id.gt(cursor_id))
          end

          # One extra row answers has_more without a second count.
          records = page.limit(limit + 1).to_a
          @has_more = records.size > limit
          records.first(limit)
        end
      end
    end
  end
end
