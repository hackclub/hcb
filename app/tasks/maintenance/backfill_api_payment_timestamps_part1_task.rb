# frozen_string_literal: true

module Maintenance
  # One-time backfill: when existing transfers, ACH transfers and checks
  # entered each state, for the columns their models now fill as they change.
  # Run once per model, after deploying that code. Safe to re-run, since it
  # only fills blank columns.
  #
  # Times come from the PaperTrail version that recorded the change. The state
  # a record is in now falls back to `updated_at` when there's no such version.
  # A state it only passed through is left blank instead, as `updated_at` would
  # date it after the states that followed.
  #
  # Left alone:
  # - `canceled_at` on transfers and ACH transfers. Cancellations used to be
  #   saved as plain rejections, so older ones stay rejections.
  # - `Disbursement#pending_at`, also known as `approved_at`. It's blank on some
  #   old transfers, and filling it in would relabel the rejected ones as
  #   canceled (Disbursement::Shared#state_text).
  #
  # Afterwards, every count in `.missing_counts` should be 0.
  class BackfillApiPaymentTimestampsPart1Task < MaintenanceTasks::Task
    # For each model, the column holding when each of its final states began.
    # Checks are in `missing_counts`, as theirs depends on several columns.
    DISBURSEMENT_TIMESTAMPS = {
      "scheduled" => :scheduled_at,
      "deposited" => :deposited_at,
      "rejected"  => :rejected_at,
      "errored"   => :errored_at,
    }.freeze
    ACH_TRANSFER_TIMESTAMPS = {
      "scheduled"  => :scheduled_at,
      "in_transit" => :in_transit_at,
      "deposited"  => :deposited_at,
      "rejected"   => :rejected_at,
      "failed"     => :failed_at,
    }.freeze
    CHECK_STATUS_ATTRIBUTES = %w[aasm_state column_id column_status increase_status].freeze

    attribute :model, :string
    validates :model, inclusion: { in: %w[Disbursement AchTransfer IncreaseCheck] }

    # How many records of each model are in a final state with no time for it.
    def self.missing_counts
      {
        "Disbursement"  => missing_by_state(Disbursement, DISBURSEMENT_TIMESTAMPS),
        "AchTransfer"   => missing_by_state(AchTransfer, ACH_TRANSFER_TIMESTAMPS),
        "IncreaseCheck" => IncreaseCheck.where.not(aasm_state: "pending").find_each.filter_map { |check|
          timestamp = check_timestamp(check.attributes)
          timestamp if timestamp && check[timestamp].nil?
        }.tally,
      }
    end

    def self.missing_by_state(model, timestamps)
      timestamps.to_h { |state, timestamp| [state, model.where(aasm_state: state, timestamp => nil).count] }
    end
    private_class_method :missing_by_state

    def self.check_timestamp(attributes)
      IncreaseCheck.lifecycle_timestamp(**attributes.slice(*CHECK_STATUS_ATTRIBUTES).symbolize_keys)
    end

    def collection
      model.constantize.all
    end

    def process(record)
      times = case record
              when Disbursement then disbursement_times(record)
              when AchTransfer then ach_transfer_times(record)
              when IncreaseCheck then check_times(record)
              end
      times = times.select { |column, time| time.present? && record[column].nil? }

      # `update_columns` leaves `updated_at` alone; nothing happened to the
      # record today.
      record.update_columns(times) if times.any?
    end

    private

    def disbursement_times(disbursement)
      state_times(disbursement, DISBURSEMENT_TIMESTAMPS)
    end

    def ach_transfer_times(transfer)
      times = state_times(transfer, ACH_TRANSFER_TIMESTAMPS)

      changes = state_changes(transfer)
      times[:approved_at] = changes.find { |from, to, _| from == "pending" && to.in?(%w[scheduled in_transit]) }&.last
      times[:approved_at] ||= transfer.updated_at if transfer.scheduled?
      times[:resent_at] = changes.reverse.find { |from, to, _| from == "deposited" && to == "in_transit" }&.last
      # Nearly every past failure was a return, and nothing recorded which
      # weren't. A failure saved since has `failed_at`, and already has
      # `returned_at` if it was one.
      times[:returned_at] = times[:failed_at] if transfer.failed? && transfer.failed_at.nil?

      times
    end

    # A state entered twice keeps the later time, as it does when AASM sets it.
    def state_times(record, timestamps)
      changes = state_changes(record)

      timestamps.to_h do |state, column|
        time = changes.reverse.find { |_, to, _| to == state }&.last
        [column, time || (record.updated_at if record.aasm_state == state)]
      end
    end

    def state_changes(record)
      versions(record).filter_map do |version|
        from, to = version.object_changes&.dig("aasm_state")
        [from, to, version.created_at] if to
      end
    end

    # Replays a check's status changes, as its stage depends on several
    # columns. A stage keeps the time it was first reached, as it does in
    # IncreaseCheck#stamp_lifecycle_timestamp.
    def check_times(check)
      times = {}
      attributes = CHECK_STATUS_ATTRIBUTES.index_with(nil)

      versions(check).each do |version|
        changes = (version.object_changes || {}).slice(*CHECK_STATUS_ATTRIBUTES)
        next if changes.empty?

        attributes.merge!(changes.transform_values(&:last))
        timestamp = self.class.check_timestamp(attributes)
        times[timestamp] ||= version.created_at if timestamp
      end

      current = self.class.check_timestamp(check.attributes)
      times[current] ||= check.updated_at if current
      times
    end

    def versions(record)
      record.versions.reorder(:created_at, :id).to_a
    end

  end
end
