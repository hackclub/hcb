# frozen_string_literal: true

module Maintenance
  # Fills the timestamps added to wires, Wise transfers, PayPal transfers and
  # check deposits for rows that changed state before the columns existed.
  #
  # Each time comes from the PaperTrail version that moved the row to the state.
  # The state a row is in now falls back to `updated_at` when no version says. A
  # state it has already left stays empty, since `updated_at` is later than that.
  #
  # `canceled_at` is never filled: nothing recorded whether an old rejection was
  # a cancellation.
  #
  # Only empty columns are written, so it's safe to run again. Afterwards this
  # should return 0 for every row:
  #
  #   SELECT 'wires', COUNT(*) FROM wires
  #   WHERE (aasm_state = 'deposited' AND deposited_at IS NULL)
  #      OR (aasm_state = 'rejected' AND rejected_at IS NULL)
  #      OR (aasm_state = 'failed' AND failed_at IS NULL)
  #   UNION ALL SELECT 'wise_transfers', COUNT(*) FROM wise_transfers
  #   WHERE (aasm_state = 'deposited' AND deposited_at IS NULL)
  #      OR (aasm_state = 'rejected' AND rejected_at IS NULL)
  #      OR (aasm_state = 'failed' AND failed_at IS NULL)
  #   UNION ALL SELECT 'paypal_transfers', COUNT(*) FROM paypal_transfers
  #   WHERE (aasm_state = 'deposited' AND deposited_at IS NULL)
  #      OR (aasm_state = 'rejected' AND rejected_at IS NULL)
  #      OR (aasm_state = 'failed' AND failed_at IS NULL)
  #   UNION ALL SELECT 'check_deposits', COUNT(*) FROM check_deposits
  #   WHERE (increase_status = 'submitted' AND sent_at IS NULL)
  #      OR (increase_status = 'deposited' AND completed_at IS NULL)
  #      OR (increase_status = 'returned' AND returned_at IS NULL)
  #      OR (increase_status = 'rejected' AND rejected_at IS NULL AND failed_at IS NULL)
  class BackfillApiPaymentTimestampsPart2Task < MaintenanceTasks::Task
    TRANSFER_TIMESTAMPS = { "deposited" => :deposited_at, "rejected" => :rejected_at, "failed" => :failed_at }.freeze
    CHECK_DEPOSIT_STATUSES = %w[submitted deposited returned rejected].freeze

    # Every row past its first state, filled or not. Rows never leave the list,
    # so a resumed run, which continues from a position in it, can't skip any.
    def collection
      rows = [Wire, WiseTransfer, PaypalTransfer].flat_map do |model|
        model.where.not(aasm_state: "pending").order(:id).ids.map { |id| [model.name, id] }
      end

      rows + CheckDeposit.where(increase_status: CHECK_DEPOSIT_STATUSES).order(:id).ids.map { |id| ["CheckDeposit", id] }
    end

    def process(row)
      model_name, id = row
      record = model_name.constantize.find(id)

      # The lock keeps a state change made during the run from being overwritten.
      record.with_lock do
        times = missing_times(record)
        # `update_columns` leaves `updated_at` alone; nothing happened to the payment today.
        record.update_columns(times) if times.any?
      end
    end

    private

    def missing_times(record)
      state_attribute = record.is_a?(CheckDeposit) ? :increase_status : :aasm_state
      current_state = record[state_attribute]

      timestamps_for(record).filter_map do |state, column|
        next if record[column].present?

        time = record.versions.where_object_changes_to(state_attribute => state).last&.created_at
        time ||= record.updated_at if state == current_state
        [column, time] if time
      end.to_h
    end

    def timestamps_for(record)
      return TRANSFER_TIMESTAMPS unless record.is_a?(CheckDeposit)

      CHECK_DEPOSIT_STATUSES.index_with { |status| record.timestamp_attribute_for(status) }
    end

  end
end
