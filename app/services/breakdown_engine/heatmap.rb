# frozen_string_literal: true

module BreakdownEngine
  class Heatmap
    def initialize(event)
      @event = event
    end

    def run
      heatmap = {}

      start = 1.year.ago - (1.year.ago.to_date.wday % 7).day

      range = start.to_date...6.days.from_now.to_date

      range.each do |date|
        heatmap[date.to_s] = 0
      end

      transactions_count = 0
      grouped_transactions = TransactionGroupingEngine::Transaction::All.new(event_id: @event.id, start_date: range.begin, end_date: range.end - 1)
      grouped_transactions.daily_activity.each do |day|
        heatmap[day["date"].to_s] = day["amount_cents"].to_i
        transactions_count += day["transaction_count"]
      end

      PendingTransactionEngine::PendingTransaction::All.new(event_id: @event.id).run.each do |transaction|
        date = transaction.date.to_s
        next unless heatmap.key?(date)

        heatmap[date] += transaction.amount_cents
        transactions_count += 1
      end

      {
        heatmap:,
        transactions_count:,
        maximum_positive_change: heatmap.values.max || 0,
        maximum_negative_change: heatmap.values.min || 0
      }
    end

  end
end
