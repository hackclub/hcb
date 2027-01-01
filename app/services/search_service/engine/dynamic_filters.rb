# frozen_string_literal: true

module SearchService
  class Engine
    module DynamicFilters
      VALID_COMPARISON_OPERATORS = {
        ">"  => :gt,
        "<"  => :lt,
        "="  => :eq,
        ">=" => :gteq,
        "<=" => :lteq
      }.freeze

      def filter_by_column(relation, column, operator, value)
        filter_by_arel_node(relation, relation.arel_table[column], operator, value)
      end

      # Compares whole days, for columns that also store a time
      def filter_by_day(relation, column, operator, value)
        day = value.to_date

        range = {
          ">"  => day.next_day.beginning_of_day..,
          "<"  => ...day.beginning_of_day,
          "="  => day.all_day,
          ">=" => day.beginning_of_day..,
          "<=" => ..day.end_of_day
        }.fetch(operator)

        relation.where(column => range)
      end

      def filter_by_arel_node(relation, arel_node, operator, value)
        operator = VALID_COMPARISON_OPERATORS.fetch(operator)
        relation.where(
          arel_node.send(operator, Arel::Nodes::BindParam.new(value))
        )
      end

    end

  end
end
