# frozen_string_literal: true

module McpService
  module Tools
    class GetBalanceHistory < Base
      INTERVALS = %w[day week month].freeze
      # Ranges up to this many days default to daily points, longer ones to monthly.
      DAILY_DEFAULT_MAX_DAYS = 90
      MAX_POINTS = 400

      tool_name "get_balance_history"
      title "Get balance history"
      description <<~DESCRIPTION.squish
        Gets an organization's balance over time: its balance at the end of each day, week (weeks end on Sunday)
        or month between start_date and end_date, oldest first, plus its current balance (ledger_balance_cents).
        Use it to answer "what was our balance on X" or to describe a trend.
        Amounts are in cents. The balance is the ledger balance (get_organization's ledger_balance_cents),
        before fees owed to HCB, and can be negative. The last point of a range that ends today is the current balance.
        Days without transactions keep the previous day's balance.
        Days are in UTC, and points reflect the ledger as it stands today (pending transactions included),
        not a snapshot of what the balance showed at the time.
        start_date defaults to a year before end_date (or the day the organization was created, if that's later but not after end_date);
        end_date defaults to today, and dates after today count as today.
        interval defaults to day for ranges up to #{DAILY_DEFAULT_MAX_DAYS} days and month for longer ones.
        At most #{MAX_POINTS} points are returned; for longer ranges use a larger interval.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations." },
          start_date: { type: "string", format: "date", description: "The first day, as an ISO 8601 date (YYYY-MM-DD)." },
          end_date: { type: "string", format: "date", description: "The last day, as an ISO 8601 date (YYYY-MM-DD). Defaults to today." },
          interval: { type: "string", enum: INTERVALS, description: "How far apart the points are (default: day for up to #{DAILY_DEFAULT_MAX_DAYS} days, else month)." }
        },
        required: ["organization_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, organization_id:, start_date: nil, end_date: nil, interval: nil)
          event = find_organization!(organization_id)
          context.authorize!(event, :show_in_v4?)

          today = Date.current
          end_date = [parse_date(end_date, "end_date") || today, today].min
          start_date = parse_date(start_date, "start_date") || default_start_date(event, end_date)
          raise InvalidArgument, "start_date (#{start_date.iso8601}) is after end_date (#{end_date.iso8601})." if start_date > end_date

          if interval.nil?
            interval = (end_date - start_date).to_i + 1 <= DAILY_DEFAULT_MAX_DAYS ? "day" : "month"
          elsif !INTERVALS.include?(interval)
            raise InvalidArgument, "interval must be one of #{INTERVALS.join(", ")}."
          end

          point_dates = point_dates(start_date, end_date, interval)

          # The same balance the web dashboard's balance graph and
          # get_organization's ledger_balance_cents read: Ledger#balance_by_date
          # sums the same items as Ledger#balance_cents.
          ledger_balance_cents = event.ledger.balance_cents
          balances = balances_on(event.ledger.balance_by_date, point_dates)
          balances[-1] = ledger_balance_cents if point_dates.last == today

          {
            organization: Serializer.organization(event),
            start_date: start_date.iso8601,
            end_date: end_date.iso8601,
            interval:,
            ledger_balance_cents:,
            balances: point_dates.zip(balances).map { |date, balance_cents| { date: date.iso8601, balance_cents: } }
          }
        end

        def default_start_date(event, end_date)
          year_before = end_date - 1.year
          created_on = event.created_at.to_date

          created_on.between?(year_before, end_date) ? created_on : year_before
        end

        def parse_date(value, name)
          return nil if value.blank?

          Date.iso8601(value.to_s)
        rescue Date::Error
          raise InvalidArgument, "#{name} must be an ISO 8601 date (YYYY-MM-DD), not #{value.to_s.inspect}."
        end

        # The last day of each interval from start_date to end_date: the first
        # and last intervals can be partial, and the last ends on end_date.
        def point_dates(start_date, end_date, interval)
          dates = []
          date = start_date
          while date <= end_date
            interval_end = { "day" => date, "week" => date.end_of_week, "month" => date.end_of_month }.fetch(interval)
            dates << [interval_end, end_date].min
            if dates.size > MAX_POINTS
              raise InvalidArgument, "That's more than #{MAX_POINTS} points. Use a larger interval (week or month) or a shorter date range."
            end

            date = interval_end + 1
          end
          dates
        end

        # `by_date` is Ledger#balance_by_date: the balance at the end of each
        # day with activity, oldest first. A day without activity has the
        # balance of the last day before it that had some (0 before the first).
        def balances_on(by_date, dates)
          entries = by_date.to_a
          index = 0
          balance_cents = 0

          dates.map do |date|
            while index < entries.size && entries[index][0] <= date
              balance_cents = entries[index][1]
              index += 1
            end
            balance_cents
          end
        end

      end

    end
  end
end
