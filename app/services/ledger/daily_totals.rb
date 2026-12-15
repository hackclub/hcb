# frozen_string_literal: true

class Ledger
  # Money raised and spent across HCB on each of the last `days` days, for the
  # admin homepage's sparklines (see Ledger::Stats for what counts).
  #
  # Card refunds and repayments come off the day's spending rather than
  # counting as money raised.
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
        raised: @dates.map { |date| { date: date.iso8601, value: by_day[:revenue][date].to_i } },
        spent: @dates.map { |date| { date: date.iso8601, value: [-by_day[:expenses][date].to_i - by_day[:expense_offsets][date].to_i, 0].max } },
      }
    end

    private

    # Cached briefly: this is every admin's landing page, and these sum every
    # organization's ledger.
    def by_day
      @by_day ||= Rails.cache.fetch("admin/index/daily_totals/v3/#{@today.iso8601}/#{@dates.size}", expires_in: 10.minutes) do
        period = [{ datetime: { "$gte": @dates.first } }, { datetime: { "$lt": @today.next_day } }]

        %i[revenue expenses expense_offsets].index_with do |kind|
          Ledger::Stats.public_send(kind, *period).unscope(:order)
                       .group(Arel.sql("DATE(ledger_items.datetime)")).sum(:amount_cents)
        end
      end
    end

  end

end
