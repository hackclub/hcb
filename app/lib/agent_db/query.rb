# frozen_string_literal: true

module AgentDb
  # Runs one agent SELECT against the agents database, as the caller's tier.
  #
  # Two things keep a query in bounds. AgentDb::Allowlist reads it first and
  # refuses anything but one SELECT over this tier's tables that calls listed
  # functions. Then the database does the same on its own: the tier's role
  # can read only its schema of views, can call only those functions, is
  # read-only, and times out.
  class Query
    MAX_ROWS = 1_000
    DEFAULT_ROWS = 100
    MAX_BYTES = 256.kilobytes
    MAX_SQL_LENGTH = 20_000

    class Rejected < Error; end

    Result = Struct.new(:columns, :rows, :truncated, :freshness, :warnings, :duration_ms, keyword_init: true) do
      def as_json(*)
        { columns:, rows:, row_count: rows.size, truncated:, freshness:, warnings: }
      end
    end

    # HCB's own names for things, for "did you mean".
    RENAMED = {
      "events" => "organizations", "ledger_items" => "transactions", "hcb_codes" => "transactions",
      "canonical_transactions" => "transactions", "canonical_pending_transactions" => "transactions",
      "disbursements" => "internal_transfers", "transfers" => "internal_transfers",
      "organizer_positions" => "organization_members", "stripe_cards" => "cards",
    }.freeze

    def initialize(user:, tier: AgentDb.tier_for(user))
      @user = user
      @tier = tier
      raise Rejected, "You don't have access to HCB's data through an agent." if tier.nil?
    end

    def run(sql, max_rows: DEFAULT_ROWS)
      sql = sql.to_s.strip.sub(/;\s*\z/, "")
      raise Rejected, "Send one SELECT statement." if sql.blank?
      raise Rejected, "That query is too long (#{MAX_SQL_LENGTH} characters at most)." if sql.length > MAX_SQL_LENGTH

      Allowlist.check!(sql, tier:)

      max_rows = max_rows.to_i.clamp(1, MAX_ROWS)
      tables = referenced_tables(sql)
      freshness = Freshness.report(tables)
      refuse_broken!(freshness)

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      columns, rows, truncated = execute(sql, max_rows)

      Result.new(
        columns:, rows:, truncated:, freshness:,
        warnings: warnings(freshness, truncated, max_rows),
        duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      )
    rescue PG::Error => e
      raise Rejected, explain(e)
    end

    private

    attr_reader :user, :tier

    def execute(sql, max_rows)
      token = Access.grant(user) if tier == :member

      Connection.reader(tier) do |db|
        raw = db.raw
        begin
          raw.exec("BEGIN TRANSACTION READ ONLY")
          raw.exec("SET LOCAL hcb.access_token = #{raw.escape_literal(token)}") if token
          # The extended protocol takes exactly one statement. The newlines
          # keep a trailing comment from swallowing the wrapper.
          raw.send_query_params("SELECT * FROM (\n#{sql}\n) AS agent_query LIMIT $1", [max_rows + 1])
          raw.set_single_row_mode
          collect(raw, max_rows)
        ensure
          raw.cancel if raw.transaction_status == PG::PQTRANS_ACTIVE
          begin
            raw.get_last_result
          rescue PG::Error
            nil
          end
          raw.exec("ROLLBACK")
        end
      end
    ensure
      Access.revoke(token) if token
    end

    def collect(raw, max_rows)
      columns = nil
      rows = []
      bytes = 0
      truncated = false
      error = nil

      while (result = raw.get_result)
        begin
          result.check
          columns ||= result.fields
          next if truncated

          result.each_row do |row|
            bytes += row.sum { |value| value.to_s.bytesize }
            if rows.size >= max_rows || bytes > MAX_BYTES
              truncated = true
              raw.cancel
              break
            end
            rows << row.map { |value| value.is_a?(BigDecimal) && value.frac.zero? ? value.to_i : value }
          end
        rescue PG::QueryCanceled
          raise unless truncated
        rescue PG::Error => e
          error ||= e
        ensure
          result.clear
        end
      end

      raise error if error

      [columns || [], rows, truncated]
    end

    # Tables a query names, by word match. Only used to report freshness, so
    # a false match costs a line in the result and nothing else.
    def referenced_tables(sql)
      words = sql.downcase.scan(/[a-z_][a-z0-9_]*/).to_set
      AgentDb.tables.select { |table| table.visible_to_tier?(tier) && words.include?(table.table_name) }
    end

    def refuse_broken!(freshness)
      freshness.each do |name, state|
        next if state[:age_seconds].present? && state[:age_seconds] <= Freshness::REFUSE_AFTER.to_i

        raise Rejected, "#{name} hasn't been refreshed #{state[:age_seconds] ? "in #{(state[:age_seconds] / 3600.0).round} hours" : "yet"}, so it can't be trusted. Tell the person HCB's agent data is out of date."
      end
    end

    def warnings(freshness, truncated, max_rows)
      list = []
      freshness.each do |name, state|
        list << "#{name} is being rebuilt: some rows may be older than fresh_as_of says." if state[:rebuilding]
        list << "#{state[:unreconciled_rows]} rows of #{name} disagree with the tables they're derived from. Totals taken from #{name} may not match sums over those tables." if state[:unreconciled_rows].to_i.positive?
        list << "#{name} is #{state[:age_seconds]} seconds old, older than it should be. Say so if the answer depends on recent changes, or use refresh_record on the rows that matter." if state[:stale] && !state[:rebuilding]
      end
      list << "Cut off at #{max_rows} rows or #{MAX_BYTES / 1024} KB. Aggregate in SQL, select fewer columns, or page with ORDER BY and OFFSET." if truncated
      list
    end

    # Postgres's message, plus what this tier needs to know to fix the query.
    def explain(error)
      message = error.message.lines.first.to_s.strip.sub(/\AERROR:\s*/, "").sub(/\APG::\w+: ERROR:\s*/, "")

      if (name = message[/relation "([^"]+)" does not exist/, 1])
        return "#{message}. #{Allowlist.table_hint(name.split(".").last)}"
      end

      if (name = message[/column "?([\w.]+)"? does not exist/, 1])
        bare = name.split(".").last
        hidden = AgentDb.tables.flat_map(&:columns).find { |column| column.name == bare && !column.visible_to_tier?(tier) }
        return "#{message}. #{bare} exists in HCB but is sensitive, so agents don't get it yet. Say it's withheld, not missing." if hidden&.sensitive?
        return "#{message}. #{bare} exists in HCB but is hidden from you: it's shown to #{hidden.audience}." if hidden
      end

      return "The query took too long and was stopped. Narrow it with WHERE, or aggregate." if message.include?("statement timeout")
      return "#{message}. Queries are read-only and can use only the tables and functions describe_data lists." if message.include?("permission denied")

      message
    end

  end
end
