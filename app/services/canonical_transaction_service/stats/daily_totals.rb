# frozen_string_literal: true

module CanonicalTransactionService
  module Stats
    # Money raised and spent across HCB on each of the last `days` days, for the
    # admin homepage's sparklines.
    #
    # Transfers between HCB organizations are left out: they'd add the same
    # amount to both series though no money entered or left HCB.
    class DailyTotals
      INTERNAL_TRANSFER_HCB_CODES = [
        ::TransactionGroupingEngine::Calculate::HcbCode::OUTGOING_DISBURSEMENT_CODE,
        ::TransactionGroupingEngine::Calculate::HcbCode::INCOMING_DISBURSEMENT_CODE,
      ].map { |code| "HCB-#{code}-%" }.freeze

      def initialize(days:, today: Date.current)
        @today = today
        @dates = ((today - (days - 1).days)..today).to_a
      end

      # @return [Hash{Symbol => Array<Hash>}] `raised:` and `spent:` series, one
      #   `{ date: "YYYY-MM-DD", value: cents }` point per day, oldest first.
      def run
        # Amounts are signed (incoming positive, outgoing negative); spending is
        # a positive magnitude for display, matching Event#total_spent_cents.
        {
          raised: @dates.map { |date| { date: date.iso8601, value: by_day.dig(date, 0).to_i } },
          spent: @dates.map { |date| { date: date.iso8601, value: by_day.dig(date, 1).to_i.abs } },
        }
      end

      private

      # One pass over the period for both series, cached briefly: this is every
      # admin's landing page, and the stats scope joins through to event plans.
      def by_day
        @by_day ||= Rails.cache.fetch("admin/index/daily_totals/v2/#{@today.iso8601}/#{@dates.size}", expires_in: 10.minutes) do
          CanonicalTransaction.included_in_stats
                              .where(date: @dates.first..@today)
                              .where("canonical_transactions.hcb_code IS NULL OR NOT (canonical_transactions.hcb_code LIKE ANY (ARRAY[?]))", INTERNAL_TRANSFER_HCB_CODES)
                              .group("canonical_transactions.date")
                              .pluck(
                                Arel.sql("canonical_transactions.date"),
                                Arel.sql("COALESCE(SUM(canonical_transactions.amount_cents) FILTER (WHERE canonical_transactions.amount_cents > 0), 0)"),
                                Arel.sql("COALESCE(SUM(canonical_transactions.amount_cents) FILTER (WHERE canonical_transactions.amount_cents < 0), 0)")
                              )
                              .to_h { |date, raised, spent| [date, [raised, spent]] }
        end
      end

    end
  end
end
