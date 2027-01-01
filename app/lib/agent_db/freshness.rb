# frozen_string_literal: true

module AgentDb
  # How current each table is, kept in meta.tables and shown to agents as the
  # `table_freshness` view and on every query result.
  #
  #   fresh_as_of     every change HCB saved before this time is in the table
  #                   (changes that skip `updated_at` wait for the next rebuild)
  #   reconciled_at   when the table was last rebuilt from scratch
  #   unreconciled_rows  rows that still fail the table's `reconcile` check
  #                   after being redone. 0 unless something is wrong.
  module Freshness
    # Past this, a table isn't late, it's broken: queries that use it fail
    # rather than answer from old data.
    REFUSE_AFTER = 24.hours

    module_function

    def state(table)
      Connection.loader { |db| db.select_one("SELECT * FROM #{META_SCHEMA}.tables WHERE name = #{db.quote(table.table_name)}") }
    end

    def all
      Connection.loader { |db| db.select_all("SELECT * FROM #{META_SCHEMA}.tables ORDER BY name") }
    end

    def record(table, **values)
      values = values.reject { |key, value| value.nil? && key != :last_error }
      return if values.empty?

      Connection.loader do |db|
        assignments = values.map { |key, value| "#{key} = #{db.quote(value)}" }.join(", ")
        db.execute("UPDATE #{META_SCHEMA}.tables SET #{assignments} WHERE name = #{db.quote(table.table_name)}")
      end
    end

    def count_rows(table)
      Connection.loader { |db| db.select_value("SELECT count(*) FROM #{DATA_SCHEMA}.#{db.quote_name(table.table_name)}") }
    end

    # What a query result says about the tables it read.
    def report(tables)
      rows = all.index_by { |row| row["name"] }
      now = Time.current

      tables.to_h do |table|
        row = rows[table.table_name] || {}
        age = row["fresh_as_of"] && (now - row["fresh_as_of"]).round
        [table.table_name, {
          fresh_as_of: row["fresh_as_of"]&.iso8601,
          age_seconds: age,
          reconciled_at: row["reconciled_at"]&.iso8601,
          stale: age.nil? || age > table.stale_after.to_i,
          rebuilding: row["needs_rebuild"] || false,
          unreconciled_rows: row["unreconciled_rows"].to_i,
        }]
      end
    end
  end
end
