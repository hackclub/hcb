# frozen_string_literal: true

module BreakdownEngine
  class Heatmap
    WEEKS = 53

    def initialize(event)
      @event = event
    end

    # Net money movement per day over the last 53 weeks, Sunday to Saturday,
    # ending with the current week: one ledger query, summed by day.
    def run
      first_day = Date.current.beginning_of_week(:sunday) - (WEEKS - 1).weeks
      days = first_day...(first_day + WEEKS.weeks)

      items = Ledger::Query.new({
                                  "$and": [
                                    { datetime: { "$gte": days.first } },
                                    { datetime: { "$lt": days.end } },
                                    Ledger::Query::Filters::VISIBLE
                                  ]
                                }).execute(ledgers: [@event.ledger]).unscope(:order)

      totals = items.group(Arel.sql("DATE(ledger_items.datetime)")).pluck(Arel.sql("DATE(ledger_items.datetime)"), Arel.sql("SUM(ledger_items.amount_cents)"), Arel.sql("COUNT(*)"))

      heatmap = days.to_h { |date| [date.to_s, 0] }
      totals.each { |date, amount_cents, _| heatmap[date.to_s] = amount_cents }

      {
        heatmap:,
        transactions_count: totals.sum { |_, _, count| count },
        maximum_positive_change: heatmap.values.max || 0,
        maximum_negative_change: heatmap.values.min || 0
      }
    end

  end
end
