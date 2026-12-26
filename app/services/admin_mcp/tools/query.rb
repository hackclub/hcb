# frozen_string_literal: true

module AdminMcp
  module Tools
    class Query < Base
      tool_name "query"
      title "Read HCB"
      description "Runs one Postgres SELECT over HCB's tables (see `describe`) and returns the rows, with a link to each record. Changes nothing."
      input_schema(
        properties: {
          sql: { type: "string", description: "One SELECT. For example: SELECT id, name, balance_cents FROM organizations ORDER BY balance_cents DESC" },
          goal: GOAL,
          limit: { type: "integer", minimum: 1, maximum: Reader::MAX_ROWS, description: "Most rows to return. #{Reader::DEFAULT_ROWS} unless you say." },
          offset: { type: "integer", minimum: 0, description: "Rows to skip, to carry on after a cut-off answer. Needs an ORDER BY." },
        },
        required: %w[sql goal]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false, title: "Read HCB")

      class << self
        private

        def perform(connection, log, sql:, limit: Reader::DEFAULT_ROWS, offset: 0)
          access = Access.new(connection)
          result = Reader.new(access).query(sql, limit:, offset:)
          log.merge!(tables: result.tables, row_count: result.rows.size, truncated: result.truncated)

          # Repeating column names on every row costs more than it helps past a few.
          rows = result.rows.size <= 20 ? result.rows.map { |row| result.columns.zip(row).to_h } : result.rows
          {
            mode: (access.mode if access.filtered?),
            columns: (result.columns if result.rows.size > 20),
            rows:,
            row_count: result.rows.size,
            truncated: result.truncated,
            next_offset: (offset + result.rows.size if result.truncated),
            hidden: hidden(result),
            user_written: result.user_written.presence,
            note: note(result, access),
          }.compact
        end

        def hidden(result)
          result.hidden.filter_map do |(table, column), ids|
            next if ids.empty?

            { what: "#{table}.#{column}", for_ids: ids.uniq.first(50), to_see_one: "submit: INSERT INTO sensitive_access (table_name, record_id, column_name) VALUES ('#{table}', #{ids.first}, '#{column}')" }
          end.presence
        end

        def note(result, access)
          notes = []
          notes << "There are more rows than this. Say so, or use count() and sum() for totals." if result.truncated
          notes << "No rows. Check the filter values with SELECT DISTINCT before concluding there's nothing. #{"This agent only sees some records, so a missing one may exist all the same." if access.filtered?}".strip if result.rows.empty?
          notes << "To let your person check this, link the page or records it came from." if !result.linked && result.rows.any?
          notes << "For organizations your person isn't on, anyone can read the ones in public_organizations and public_transactions." if result.rows.empty? && !access.staff? && !access.limited?
          notes.join(" ").presence
        end

      end

    end
  end
end
