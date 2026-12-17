# frozen_string_literal: true

module Column
  # Keeps Column's FS Main available balance at FLOATING_BALANCE by sending a
  # same-day ACH between FS Main and the sweep account:
  #
  # - Above FLOATING_BALANCE: pushes the excess out (ACH CREDIT).
  # - Below FLOATING_BALANCE: pulls the shortfall in (ACH DEBIT). Pulls larger
  #   than MANUAL_REVIEW_THRESHOLD are held until someone enables the
  #   `bypass_next_column_sweep_manual_review` Flipper flag.
  #
  # Runs once per business day (see config/schedule.yml) early enough to make a
  # same-day ACH window. It skips (and alerts) while a previous sweep is still
  # in flight, since the balance doesn't reflect it yet.
  class SweepJob < ApplicationJob
    MINIMUM_AVG_BALANCE = 5_000_000_00 # 5 mil
    FLOATING_BALANCE = MINIMUM_AVG_BALANCE + 500_000_00 # 5.5 mil
    MANUAL_REVIEW_THRESHOLD = 400_000_00 # 400k
    BYPASS_FLAG = :bypass_next_column_sweep_manual_review
    COMPANY_ENTRY_DESCRIPTION = "HCB-SWEEP"

    # Column ACH transfer statuses for a transfer that hasn't settled yet.
    IN_FLIGHT_STATUSES = %w[
      PRE_REVIEW INITIATED HOLD SCHEDULED PENDING_SUBMISSION SUBMITTED MANUAL_REVIEW MANUAL_REVIEW_APPROVED
    ].freeze
    # Statuses where Column has stopped the transfer for review.
    NEEDS_ATTENTION_STATUSES = %w[PRE_REVIEW HOLD MANUAL_REVIEW].freeze

    IN_FLIGHT_LOOKBACK = 7.days
    IN_FLIGHT_MAX_PAGES = 50

    class MissingCounterpartyError < StandardError; end
    class UnexpectedResponseError < StandardError; end
    class MissingAccountNumberError < StandardError; end

    LOCK_KEY = Zlib.crc32("Column::SweepJob")

    queue_as :low
    # Don't retry: a retry can land after the same-day ACH cutoff or on the
    # next day. The next scheduled run picks up where this one left off.
    sidekiq_options retry: false

    def perform
      return unless Time.current.workday?

      with_lock { sweep }
    end

    private

    def sweep
      # The balance doesn't reflect a sweep that hasn't settled, so sweeping
      # again now could move the same money twice. Check before reading the
      # balance, so a sweep that settles in between is already in it.
      if (in_flight = in_flight_sweep)
        Rails.error.unexpected "Column::SweepJob skipped: previous sweep #{in_flight["id"]} is still #{in_flight["status"]}"
        return
      end

      account = ::ColumnService.get("/bank-accounts/#{ColumnService::Accounts::FS_MAIN}")
      balance = account["balances"]["available_amount"]
      difference = balance - FLOATING_BALANCE

      if balance < MINIMUM_AVG_BALANCE
        Rails.error.unexpected "Column available balance (#{money(balance)}) is under #{money(MINIMUM_AVG_BALANCE)}"
      end

      return if difference.zero?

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
        idempotency_key: "column_sweep_#{Time.current.utc.to_date.iso8601}",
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

    def in_flight_sweep
      params = { bank_account_id: ColumnService::Accounts::FS_MAIN, "created.gte": IN_FLIGHT_LOOKBACK.ago.utc.iso8601, limit: 100 }

      IN_FLIGHT_MAX_PAGES.times do
        response = ColumnService.get("/transfers/ach", params)
        transfers = response["transfers"]
        raise UnexpectedResponseError, "Column ACH transfer list response is missing `transfers`" unless transfers.is_a?(Array)

        has_more = response["has_more"]
        raise UnexpectedResponseError, "Column ACH transfer list response is missing `has_more`" unless [true, false].include?(has_more)
        raise UnexpectedResponseError, "Column ACH transfer list returned an empty page with more to come" if has_more && transfers.empty?

        sweeps = transfers.select { |t| sweep?(t) }
        if sweeps.any? { |t| t["id"].blank? || t["status"].blank? }
          raise UnexpectedResponseError, "Column ACH transfer list has a sweep without an id or status"
        end

        in_flight = sweeps.find { |t| IN_FLIGHT_STATUSES.include?(t["status"]) }
        return in_flight if in_flight
        return nil unless has_more

        params[:starting_after] = transfers.last["id"]
      end

      raise UnexpectedResponseError, "Too many Column ACH transfers to check for an in-flight sweep"
    end

    def sweep?(transfer)
      transfer["company_entry_description"] == COMPANY_ENTRY_DESCRIPTION ||
        transfer["description"].to_s.start_with?("#{COMPANY_ENTRY_DESCRIPTION}:")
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
