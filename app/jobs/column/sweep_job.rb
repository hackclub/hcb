# frozen_string_literal: true

module Column
  # Keeps Column's FS Main available balance near FLOATING_BALANCE by sending an
  # ACH between FS Main and the sweep account:
  #
  # - Above FLOATING_BALANCE: pushes the excess out (ACH CREDIT).
  # - Below FLOATING_BALANCE: pulls the shortfall in (ACH DEBIT). Pulls larger
  #   than MANUAL_REVIEW_THRESHOLD are held until someone enables the
  #   `bypass_next_column_sweep_manual_review` Flipper flag.
  #
  # Checks once per business day (see config/schedule.yml), early enough to make
  # a same-day ACH window, but only moves money when either:
  #
  # - The weekly sweep is due. That's Thursday, or Friday if there hasn't been a
  #   sweep since Thursday (e.g. a holiday or a missed run). It pushes any excess
  #   and pulls only when below PULL_TRIGGER.
  # - The difference is large: an excess over LARGE_SURPLUS or a shortfall over
  #   MANUAL_REVIEW_THRESHOLD.
  #
  # It never sends while a previous sweep is still in flight, since the balance
  # doesn't reflect it yet. A pull stays in flight until Column makes the funds
  # available, two banking days after its effective date.
  #
  # Enable the `pause_column_sweeps` Flipper flag to stop transfers. The job
  # keeps checking, and reports what it would have sent.
  class SweepJob < ApplicationJob
    MINIMUM_AVG_BALANCE = 5_000_000_00 # 5 mil
    FLOATING_BALANCE = MINIMUM_AVG_BALANCE + 500_000_00 # 5.5 mil
    PULL_TRIGGER = 5_250_000_00 # 5.25 mil
    LARGE_SURPLUS = 1_000_000_00 # 1 mil
    MANUAL_REVIEW_THRESHOLD = 400_000_00 # 400k
    WEEKLY_SWEEP_DAYS = [4, 5].freeze # Thursday, then Friday as a fallback
    BYPASS_FLAG = :bypass_next_column_sweep_manual_review
    PAUSE_FLAG = :pause_column_sweeps
    COMPANY_ENTRY_DESCRIPTION = "HCB-SWEEP"
    IDEMPOTENCY_KEY_PREFIX = "column_sweep_"

    # Column ACH transfer statuses for a transfer that hasn't settled yet.
    IN_FLIGHT_STATUSES = %w[
      PRE_REVIEW INITIATED HOLD SCHEDULED PENDING_SUBMISSION SUBMITTED MANUAL_REVIEW MANUAL_REVIEW_APPROVED
    ].freeze
    # Statuses where Column has stopped the transfer for review.
    NEEDS_ATTENTION_STATUSES = %w[PRE_REVIEW HOLD MANUAL_REVIEW].freeze

    # Statuses where a transfer ended without moving money.
    FAILED_STATUSES = %w[RETURNED CANCELED].freeze

    # Longer than the week between sweeps, so one that's stuck is still found by
    # the next weekly run.
    LOOKBACK = 14.days
    MAX_PAGES = 100

    class MissingCounterpartyError < StandardError; end
    class UnexpectedResponseError < StandardError; end
    class MissingAccountNumberError < StandardError; end

    LOCK_KEY = Zlib.crc32("Column::SweepJob")

    queue_as :low
    # Don't retry: a retry can land after the same-day ACH cutoff or on the
    # next day. The next scheduled run picks up where this one left off.
    sidekiq_options retry: false

    # Whether a Column ACH transfer (from the API or a webhook) is one of our
    # sweeps.
    def self.sweep?(transfer)
      return false if transfer["is_incoming"]

      transfer["company_entry_description"] == COMPANY_ENTRY_DESCRIPTION ||
        transfer["idempotency_key"].to_s.start_with?(IDEMPOTENCY_KEY_PREFIX)
    end

    def perform
      with_lock { sweep } if Time.current.workday?

      # Finish-only check-in; see PendingTransactionEngine::NightlyJob for why
      # there's no start event. The cron also runs on holidays, so check in then
      # too.
      Appsignal::CheckIn.cron("column_sweep_job")
    end

    private

    def sweep
      # The balance doesn't reflect a sweep that hasn't settled, so sweeping
      # again now could move the same money twice. List sweeps before reading the
      # balance, so a sweep that settles in between is already in it.
      sweeps = recent_sweeps
      in_flight = sweeps.find { |sweep| IN_FLIGHT_STATUSES.include?(sweep["status"]) }
      weekly_sweep_due = weekly_sweep_due?(sweeps)

      account = ::ColumnService.get("/bank-accounts/#{ColumnService::Accounts::FS_MAIN}")
      balance = account["balances"]["available_amount"]
      difference = balance - FLOATING_BALANCE

      if balance < MINIMUM_AVG_BALANCE
        Rails.error.unexpected "Column available balance (#{money(balance)}) is under #{money(MINIMUM_AVG_BALANCE)}"
      end

      if in_flight
        # Being in flight is normal for a few days after a sweep, so only alert
        # when it's stuck or is holding up the weekly sweep.
        if weekly_sweep_due || NEEDS_ATTENTION_STATUSES.include?(in_flight["status"])
          Rails.error.unexpected "Column::SweepJob skipped: previous sweep #{in_flight["id"]} is still #{in_flight["status"]}"
        end
        return
      end

      return unless transfer_due?(balance, sweeps, weekly_sweep_due:)

      needs_approval = difference.negative? && difference.abs > MANUAL_REVIEW_THRESHOLD
      if needs_approval && !Flipper.enabled?(BYPASS_FLAG)
        Rails.error.unexpected "Column::SweepJob needs to pull #{money(difference.abs)} into Column, which is over #{money(MANUAL_REVIEW_THRESHOLD)}. Requires human approval by enabling the `#{BYPASS_FLAG}` Flipper flag."
        return
      end

      counterparty_account_number = Credentials.fetch(:COLUMN_SWEEP, :COUNTERPARTY_ACCOUNT_NUMBER)
      counterparty_routing_number = Credentials.fetch(:COLUMN_SWEEP, :COUNTERPARTY_ROUTING_NUMBER)
      if counterparty_account_number.blank? || counterparty_routing_number.blank?
        raise MissingCounterpartyError, "COLUMN_SWEEP__COUNTERPARTY_ACCOUNT_NUMBER and COLUMN_SWEEP__COUNTERPARTY_ROUTING_NUMBER must be set"
      end

      description = if difference.positive?
                      "#{COMPANY_ENTRY_DESCRIPTION}: Transfer from Column to reduce balance to #{money(FLOATING_BALANCE)}"
                    else
                      "#{COMPANY_ENTRY_DESCRIPTION}: Transfer to Column to increase balance to #{money(FLOATING_BALANCE)}"
                    end

      transfer = {
        # One sweep per day. A retried or duplicated run on the same day reuses
        # the key, so Column won't originate a second transfer.
        idempotency_key: "#{IDEMPOTENCY_KEY_PREFIX}#{Time.current.utc.to_date.iso8601}",
        amount: difference.abs,
        currency_code: "USD",
        type: difference.positive? ? "CREDIT" : "DEBIT",
        entry_class_code: "CCD",
        counterparty: {
          account_number: counterparty_account_number,
          routing_number: counterparty_routing_number,
        },
        description:,
        company_entry_description: COMPANY_ENTRY_DESCRIPTION,
        account_number_id: account_number_id,
        same_day: true,
      }
      if Flipper.enabled?(PAUSE_FLAG)
        Rails.error.unexpected "Column::SweepJob is paused by the `#{PAUSE_FLAG}` Flipper flag. It would have sent a #{money(difference.abs)} #{transfer[:type]}."
        return
      end

      # Approval covers a single large pull. Consume it before sending, so a
      # failed or ambiguous attempt needs a fresh approval.
      Flipper.disable(BYPASS_FLAG) if needs_approval

      response = ColumnService.post("/transfers/ach", transfer)

      if NEEDS_ATTENTION_STATUSES.include?(response["status"])
        Rails.error.unexpected "Column::SweepJob transfer #{response["id"]} (#{money(difference.abs)} #{transfer[:type]}) is #{response["status"]}"
      end
    end

    # Only one sweep decision runs at a time, across processes.
    def with_lock
      ActiveRecord::Base.connection_pool.with_connection do |conn|
        if conn.select_value("SELECT pg_try_advisory_lock(#{LOCK_KEY})")
          begin
            yield
          ensure
            conn.select_value("SELECT pg_advisory_unlock(#{LOCK_KEY})")
          end
        else
          Rails.error.unexpected "Column::SweepJob skipped: another sweep is already running"
        end
      end
    end

    def transfer_due?(balance, sweeps, weekly_sweep_due:)
      surplus = balance - FLOATING_BALANCE

      # Large pulls still need approval. If the last push was returned or
      # canceled, leave the next one to the weekly sweep.
      return true if -surplus > MANUAL_REVIEW_THRESHOLD
      return true if surplus > LARGE_SURPLUS && !last_push_failed?(sweeps)

      weekly_sweep_due && (surplus.positive? || balance < PULL_TRIGGER)
    end

    def last_push_failed?(sweeps)
      last_push = sweeps.select { |sweep| sweep["type"] == "CREDIT" }.max_by { |sweep| Time.iso8601(sweep["created_at"]) }

      last_push.present? && FAILED_STATUSES.include?(last_push["status"])
    end

    # Any sweep since Thursday counts as the weekly sweep, even one that was
    # returned or canceled, so that Friday doesn't resend it.
    def weekly_sweep_due?(sweeps)
      return false unless WEEKLY_SWEEP_DAYS.include?(Time.current.wday)

      window_start = Time.current.beginning_of_week(:thursday)
      sweeps.none? { |sweep| Time.iso8601(sweep["created_at"]) >= window_start }
    end

    def recent_sweeps
      params = { bank_account_id: ColumnService::Accounts::FS_MAIN, "created.gte": LOOKBACK.ago.utc.iso8601, limit: 100 }
      sweeps = []

      MAX_PAGES.times do
        response = ColumnService.get("/transfers/ach", params)
        transfers = response["transfers"]
        raise UnexpectedResponseError, "Column ACH transfer list response is missing `transfers`" unless transfers.is_a?(Array)

        has_more = response["has_more"]
        raise UnexpectedResponseError, "Column ACH transfer list response is missing `has_more`" unless [true, false].include?(has_more)
        raise UnexpectedResponseError, "Column ACH transfer list returned an empty page with more to come" if has_more && transfers.empty?

        sweeps.concat(transfers.select { |transfer| self.class.sweep?(transfer) })
        if sweeps.any? { |sweep| sweep.values_at("id", "status", "created_at").any?(&:blank?) }
          raise UnexpectedResponseError, "Column ACH transfer list has a sweep without an id, status, or created_at"
        end

        return sweeps unless has_more

        params[:starting_after] = transfers.last["id"]
      end

      raise UnexpectedResponseError, "Too many Column ACH transfers to check for previous sweeps"
    end

    # Sweeps are sent from the sweeps organization's own Column account number,
    # so the ledger maps both sides to it.
    def account_number_id
      event = Event.find(EventMappingEngine::EventIds::SVB_SWEEPS)
      column_id = event.column_account_number&.column_id
      raise MissingAccountNumberError, "Event ##{event.id} has no Column account number to send sweeps from" if column_id.blank?

      column_id
    end

    def money(cents)
      ApplicationController.helpers.render_money(cents)
    end

  end
end
