# frozen_string_literal: true

module Maintenance
  # One-time backfill: record the fee on payment attempts sent before
  # Payment::Attempt started storing it in fee_cents. A Wise transfer in a
  # foreign currency is worked out at today's exchange rate, so its fee may
  # differ slightly from the one emailed when it was sent. Wise transfers with
  # no final USD amount are skipped, since a quote isn't what was actually paid.
  class BackfillPaymentAttemptFeesTask < MaintenanceTasks::Task
    def collection
      Payment::Attempt.where(aasm_state: %w[sent successful], fee_cents: nil).where.not(payout_id: nil)
    end

    def process(attempt)
      payout = attempt.payout
      return if payout.is_a?(WiseTransfer) && payout.usd_amount_cents.nil?

      fee_cents = attempt.calculate_fee_cents
      return if fee_cents.nil? || fee_cents.negative?

      # Successful attempts refuse updates, so skip validations.
      attempt.update_columns(fee_cents:)
    end

  end
end
