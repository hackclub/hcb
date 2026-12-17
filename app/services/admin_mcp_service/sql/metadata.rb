# frozen_string_literal: true

module AdminMcpService
  module Sql
    # Read-only PostgreSQL schema metadata helpers used by Validator,
    # SchemaOverview, DescribeTable, and Runner error hints.
    module Metadata
      class << self
        def raw_columns_for(table_name, conn: nil)
          table = table_name.to_s.downcase
          sql = <<~SQL
            SELECT column_name
            FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = $1
            ORDER BY ordinal_position
          SQL

          result = exec_query(sql, [table], conn:)
          result.column_values(0)
        end

        def row_estimates(table_names, conn: nil)
          return {} if table_names.empty?

          placeholders = table_names.each_index.map { |i| "$#{i + 1}" }.join(", ")
          sql = <<~SQL
            SELECT c.relname, GREATEST(c.reltuples::bigint, 0) AS estimated_rows
            FROM pg_catalog.pg_class c
            JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = 'public'
              AND c.relkind IN ('r', 'p', 'v', 'm')
              AND c.relname IN (#{placeholders})
          SQL

          result = exec_query(sql, table_names, conn:)
          result.each_with_object({}) { |row, h| h[row["relname"]] = row["estimated_rows"].to_i }
        end

        def table_columns_detail(table_name, conn: nil)
          table = table_name.to_s.downcase
          sql = <<~SQL
            SELECT column_name, data_type, udt_name, is_nullable, column_default
            FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = $1
            ORDER BY ordinal_position
          SQL

          exec_query(sql, [table], conn:).map do |row|
            {
              name: row["column_name"],
              type: row["data_type"] == "USER-DEFINED" ? row["udt_name"] : row["data_type"],
              nullable: row["is_nullable"] == "YES",
              default: row["column_default"]
            }
          end
        end

        def table_indexes(table_name, conn: nil)
          table = table_name.to_s.downcase
          sql = <<~SQL
            SELECT indexname, indexdef
            FROM pg_catalog.pg_indexes
            WHERE schemaname = 'public' AND tablename = $1
            ORDER BY indexname
          SQL

          exec_query(sql, [table], conn:).map do |row|
            { name: row["indexname"], definition: row["indexdef"] }
          end
        end

        def column_stats(table_name, allowed_columns, conn: nil)
          return {} if allowed_columns.empty?

          table = table_name.to_s.downcase
          placeholders = allowed_columns.each_index.map { |i| "$#{i + 2}" }.join(", ")
          sql = <<~SQL
            SELECT attname, null_frac, n_distinct, most_common_vals::text AS mcv
            FROM pg_catalog.pg_stats
            WHERE schemaname = 'public'
              AND tablename = $1
              AND attname IN (#{placeholders})
          SQL

          exec_query(sql, [table, *allowed_columns], conn:).each_with_object({}) do |row, h|
            col = row["attname"]
            entry = {
              fill_rate: (1.0 - row["null_frac"].to_f).round(4),
              n_distinct: row["n_distinct"].to_f
            }
            if !Catalog.sensitive_sample_column?(col) && row["mcv"].present?
              samples = parse_pg_array_preview(row["mcv"])
              entry[:sample_values] = samples if samples.any?
            end
            h[col] = entry
          end
        rescue PG::Error
          # pg_stats may not be readable by restricted roles; degrade gracefully.
          {}
        end

        def freshness(conn)
          row = conn.exec_params(<<~SQL, []).first
            SELECT
              pg_is_in_recovery() AS in_recovery,
              CASE
                WHEN pg_is_in_recovery() AND pg_last_xact_replay_timestamp() IS NOT NULL
                THEN EXTRACT(EPOCH FROM (clock_timestamp() - pg_last_xact_replay_timestamp()))
                ELSE 0
              END AS replica_lag_seconds
          SQL

          {
            as_of: Time.current.utc.iso8601,
            in_recovery: ["t", true].include?(row["in_recovery"]),
            replica_lag_seconds: row["replica_lag_seconds"].to_f.round(2)
          }
        rescue PG::Error
          { as_of: Time.current.utc.iso8601 }
        end

        def model_enums_for(table_name)
          model = model_for_table(table_name)
          return {} unless model

          model.defined_enums.transform_values(&:dup)
        end

        private

        def exec_query(sql, params, conn:)
          if conn
            conn.exec_params(sql, params)
          else
            Connection.exec_params(sql, params)
          end
        end

        def model_for_table(table_name)
          @models_by_table ||= begin
            Rails.application.eager_load! unless Rails.application.config.eager_load
            ApplicationRecord.descendants
                             .reject(&:abstract_class?)
                             .select { |m| m.name.present? && !m.name.start_with?("#<") }
                             .index_by(&:table_name)
          end
          @models_by_table[table_name.to_s.downcase]
        end

        def parse_pg_array_preview(raw, max_items: 5)
          inner = raw.to_s.delete_prefix("{").delete_suffix("}")
          return [] if inner.blank?

          inner.split(",").first(max_items).map { |v| v.delete_prefix('"').delete_suffix('"').truncate(40) }
        end

      end

    end
  end
end
