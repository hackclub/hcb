# frozen_string_literal: true

module Maintenance
  # Payments canceled before `canceled_at` existed don't record when that
  # happened. The PaperTrail version that moved the payment to `canceled` does;
  # a payment without one falls back to `updated_at`.
  #
  # Run it once the release that adds the column is fully deployed, so that
  # cancellations made by the previous release are picked up too. Afterwards
  # this should be 0:
  #
  #   SELECT COUNT(*) FROM payments WHERE aasm_state = 'canceled' AND canceled_at IS NULL
  class BackfillPaymentCanceledAtTask < MaintenanceTasks::Task
    def collection
      Payment.where(aasm_state: "canceled", canceled_at: nil)
    end

    def process(payment)
      cancellation = payment.versions.where_object_changes_to(aasm_state: "canceled").last

      # `update_columns` leaves `updated_at` alone; nothing happened to the payment today.
      payment.update_columns(canceled_at: cancellation&.created_at || payment.updated_at)
    end

  end
end
