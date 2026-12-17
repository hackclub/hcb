# frozen_string_literal: true

module AdminMcpService
  module Tools
    # Step 2 of two-step schema discovery: returns exact allowed columns, types,
    # nullability, Rails enums, indexes, and non-PII fill rates/sample values for
    # one or more specific cataloged tables.
    class DescribeTable < Base
      MAX_TABLES_PER_CALL = 10

      tool_name "describe_table"
      title "Describe table"
      description <<~DESCRIPTION.squish
        Returns exact queryable columns, PostgreSQL types, nullability, Rails enum
        mappings, indexes, and planner fill rates / non-PII sample values for one or
        more HCB tables. Restricted credential/encrypted columns are omitted.
      DESCRIPTION
      input_schema(
        properties: {
          table: {
            type: "string",
            description: "Single table name to describe (e.g. 'events', 'ledger_items')."
          },
          tables: {
            type: "array",
            items: { type: "string" },
            maxItems: MAX_TABLES_PER_CALL,
            description: "Optional list of up to #{MAX_TABLES_PER_CALL} table names to describe in one call."
          },
          include_stats: {
            type: "boolean",
            description: "Include fill rates and safe non-PII sample values from pg_stats (default true)."
          }
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(_context, table: nil, tables: nil, include_stats: true)
          requested = Array(tables).map { |t| t.to_s.strip.downcase }.compact_blank
          requested.unshift(table.to_s.strip.downcase) if table.present?
          requested.uniq!

          raise InvalidArgument, "Provide `table` or `tables` to describe." if requested.empty?
          if requested.size > MAX_TABLES_PER_CALL
            raise InvalidArgument, "Describe at most #{MAX_TABLES_PER_CALL} tables per call."
          end

          entries = requested.map { |name| resolve_table!(name) }

          described = AdminMcpService::Sql::Connection.with_read_only_connection do |conn|
            estimates = AdminMcpService::Sql::Metadata.row_estimates(entries.map(&:name), conn:)

            entries.map do |entry|
              raw_details = AdminMcpService::Sql::Metadata.table_columns_detail(entry.name, conn:)
              allowed_details = raw_details.reject { |c| Catalog.excluded_column?(entry.name, c[:name]) }
              excluded_count = raw_details.size - allowed_details.size
              enums = AdminMcpService::Sql::Metadata.model_enums_for(entry.name)
              stats = include_stats ? AdminMcpService::Sql::Metadata.column_stats(entry.name, allowed_details.map { |c| c[:name] }, conn:) : {}

              columns = allowed_details.map do |col|
                col_stat = stats[col[:name]] || {}
                col_enum = enums[col[:name]]
                col.merge(
                  enum: col_enum,
                  fill_rate: col_stat[:fill_rate],
                  n_distinct: col_stat[:n_distinct],
                  sample_values: col_stat[:sample_values]
                ).compact
              end

              {
                table: entry.name,
                domain: entry.domain,
                description: entry.description,
                primary_key: entry.primary_key,
                time_column: entry.time_column,
                url_template: entry.url_template,
                estimated_rows: estimates[entry.name],
                excluded_column_count: excluded_count,
                columns:,
                indexes: AdminMcpService::Sql::Metadata.table_indexes(entry.name, conn:)
              }.compact
            end
          end

          { tables: described }
        end

        def resolve_table!(name)
          entry = Catalog.fetch(name)
          return entry if entry

          if Catalog.forbidden_table?(name)
            raise InvalidArgument, "Table '#{name}' is restricted and cannot be described."
          end

          suggestions = Catalog.suggest_tables(name)
          hint = suggestions.any? ? " Did you mean: #{suggestions.join(", ")}?" : " Call schema_overview to list queryable tables."
          raise InvalidArgument, "Unknown or uncataloged table '#{name}'.#{hint}"
        end

      end

    end
  end
end
