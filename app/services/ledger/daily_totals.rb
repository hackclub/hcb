# frozen_string_literal: true

class Ledger
  # Money raised and spent across HCB on each of the last `days` days, for the
  # admin homepage's sparklines, from settled ledger items.
  #
  # Transfers between HCB organizations are left out: they'd add the same
  # amount to both series though no money entered or left HCB. Card refunds
  # and repayments come off spending rather than counting as money raised.
  class DailyTotals
    def initialize(days:, today: Date.current)
      @today = today
      @dates = ((today - (days - 1).days)..today).to_a
    end

    # @return [Hash{Symbol => Array<Hash>}] `raised:` and `spent:` series, one
    #   `{ date: "YYYY-MM-DD", value: cents }` point per day, oldest first.
    def run
      # Amounts are signed (incoming positive, outgoing negative); spending is
      # a positive magnitude for display, matching Event#total_spent_cents. A
      # day that only saw refunds spent nothing, not a negative amount.
      {
        raised: @dates.map { |date| { date: date.iso8601, value: by_day.dig(date, 0).to_i } },
        spent: @dates.map { |date| { date: date.iso8601, value: [-by_day.dig(date, 1).to_i, 0].max } },
      }
    end

    private

    # One pass over the period for both series, cached briefly: this is every
    # admin's landing page, and the stats scope joins through to event plans.
    def by_day
      @by_day ||= Rails.cache.fetch("admin/index/daily_totals/v3/#{@today.iso8601}/#{@dates.size}", expires_in: 10.minutes) do
        expense_offset = "ledger_items.id IN (#{Ledger::Item.expense_offset.select(:id).to_sql})"

        Ledger::Item.included_in_stats.settled.not_internal_transfer
                    .where(datetime: @dates.first.beginning_of_day..@today.end_of_day)
                    .group(Arel.sql("DATE(ledger_items.datetime)"))
                    .pluck(
                      Arel.sql("DATE(ledger_items.datetime)"),
                      Arel.sql("COALESCE(SUM(ledger_items.amount_cents) FILTER (WHERE ledger_items.amount_cents > 0 AND NOT (#{expense_offset})), 0)"),
                      Arel.sql("COALESCE(SUM(ledger_items.amount_cents) FILTER (WHERE ledger_items.amount_cents < 0 OR (#{expense_offset})), 0)")
                    )
                    .to_h { |date, raised, spent| [date, [raised, spent]] }
      end
    end

  end

end
