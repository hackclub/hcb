# frozen_string_literal: true

module AdminMcpService
  module Tools
    # Step 1 of two-step schema discovery: lists readable tables grouped/filterable
    # by domain with description, primary key, time column, URL template, and
    # estimated row count. Deliberately omits columns to keep context compact.
    class SchemaOverview < Base
      tool_name "schema_overview"
      title "Schema overview"
      description <<~DESCRIPTION.squish
        Lists HCB's queryable PostgreSQL tables with domain, description, primary key,
        time column, HCB web URL template, and estimated row count (columns omitted to
        save context). Filter by `domain` or `search`, then call `describe_table` on
        the specific tables you plan to query.
      DESCRIPTION
      input_schema(
        properties: {
          domain: {
            type: "string",
            enum: Catalog::DOMAINS,
            description: "Optional domain filter (#{Catalog::DOMAINS.join(", ")})."
          },
          search: {
            type: "string",
            description: "Optional case-insensitive substring match against table name or description."
          }
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(_context, domain: nil, search: nil)
          if domain.present? && !Catalog::DOMAINS.include?(domain.to_s.downcase)
            raise InvalidArgument, "Unknown domain #{domain.inspect}. Valid domains: #{Catalog::DOMAINS.join(", ")}."
          end

          entries = Catalog.tables(domain:, search:)
          estimates = AdminMcpService::Sql::Metadata.row_estimates(entries.map(&:name))

          tables = entries.map do |entry|
            {
              table: entry.name,
              domain: entry.domain,
              description: entry.description,
              primary_key: entry.primary_key,
              time_column: entry.time_column,
              url_template: entry.url_template,
              estimated_rows: estimates[entry.name]
            }.compact
          end

          {
            domains: Catalog::DOMAINS,
            table_count: tables.size,
            tables:
          }
        end

      end

    end
  end
end
