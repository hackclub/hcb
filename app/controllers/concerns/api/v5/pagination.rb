# frozen_string_literal: true

module Api
  module V5
    # Pages a list by the values of its last row, so rows added meanwhile don't
    # shift it. Each method returns a Page for `v5_list` to render.
    module Pagination
      extend ActiveSupport::Concern

      Page = Data.define(:records, :has_more, :next_cursor)
      DEFAULT_LIMIT = 25

      private

      def page_limit = query_params.fetch("limit", DEFAULT_LIMIT)

      # `order` is a list of [column, :asc or :desc] that never change once a row
      # exists, ending in the ID. A column can be "table.column"; its value is then
      # read from the record's method of the same name.
      def paginate(relation, order: [[:created_at, :desc], [:id, :desc]])
        records = rows_after(relation, order, page_limit + 1)
        page_of(records) { |record| order_values(record, order) }
      end

      # For a list that can only be filtered in Ruby: takes the rows off the page
      # that the block rejects. A page can come out short, or empty, with more to
      # follow.
      def paginate_scanned(relation, order: [[:created_at, :desc], [:id, :desc]], &)
        page = paginate(relation, order:)
        page.with(records: yield(page.records))
      end

      # Pages a list that is computed rather than stored. `key` gives a stable,
      # unique value for an item.
      def paginate_array(items, key:)
        from = 0
        if @cursor
          last_key, last_index = @cursor
          from = (items.index { |item| key.to_proc.call(item).to_s == last_key } || last_index) + 1
        end

        page_of(items.drop(from).first(page_limit + 1)) { |item| [key.to_proc.call(item).to_s, items.index(item)] }
      end

      # Pages several kinds of record as one list, newest first. `relations` maps a
      # type name to its relation, each already scoped. Gives [type, record] pairs.
      def paginate_union(relations, order: :created_at)
        rows = relations.flat_map do |type, relation|
          union_after(relation, type.to_s, order).limit(page_limit + 1).map { |record| [type.to_s, record] }
        end
        keys = ->((type, record)) { [record.public_send(order), type, record.id] }

        page_of(rows.sort_by(&keys).reverse.first(page_limit + 1)) { |row| keys.call(row).map { |value| cursor_value(value) } }
      end

      def union_after(relation, type, order)
        table = relation.klass.arel_table
        relation = relation.reorder(table[order].desc, table[:id].desc)
        return relation if @cursor.nil?

        time, last_type, last_id = @cursor
        same_time = table[order].eq(time)
        same_time = case type <=> last_type
                    when -1 then same_time
                    when 0 then same_time.and(table[:id].lt(last_id))
                    end
        relation.where(same_time ? table[order].lt(time).or(same_time) : table[order].lt(time))
      end

      def page_of(records)
        has_more = records.size > page_limit
        records = records.first(page_limit)
        cursor = Api::V5::Cursor.encode(yield(records.last), operation: current_operation, filters: cursor_filters) if has_more

        Page.new(records:, has_more:, next_cursor: cursor)
      end

      def rows_after(relation, order, limit)
        order = flipped(order) if query_params["sort_order"] == "asc"
        columns = order.map { |column, direction| [column_sql(relation, column), direction] }
        relation = relation.reorder(Arel.sql(columns.map { |column, direction| "#{column} #{direction.to_s.upcase}" }.join(", ")))

        if @cursor
          comparison = order.first.last == :desc ? "<" : ">"
          names = columns.map(&:first).join(", ")
          relation = relation.where("(#{names}) #{comparison} (#{columns.map { "?" }.join(", ")})", *@cursor)
        end
        relation.limit(limit).to_a
      end

      def flipped(order) = order.map { |column, direction| [column, direction == :desc ? :asc : :desc] }

      def column_sql(relation, column)
        table, name = column.to_s.include?(".") ? column.to_s.split(".") : [relation.klass.table_name, column]

        "#{relation.connection.quote_table_name(table)}.#{relation.connection.quote_column_name(name)}"
      end

      def order_values(record, order)
        order.map { |column, _| cursor_value(record.public_send(column.to_s.split(".").last)) }
      end

      # Times keep their microseconds: a cursor that rounds them skips rows
      def cursor_value(value) = value.respond_to?(:utc) ? value.utc.iso8601(6) : value

    end
  end
end
