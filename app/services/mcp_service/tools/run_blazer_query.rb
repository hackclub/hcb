# frozen_string_literal: true

module McpService
  module Tools
    # Executes ad-hoc SQL queries through Blazer's sandbox (separate read-only
    # connection, statement timeout, rolled-back transaction, and audit log).
    class RunBlazerQuery < Base
      DEFAULT_DATA_SOURCE = "main"
      DEFAULT_LIMIT = 100
      MAX_LIMIT = 500
      QUERIES_PER_MINUTE = 30
      SLOTS = Concurrent::Semaphore.new([ENV.fetch("RAILS_MAX_THREADS", 3).to_i / 3, 1].max)

      tool_name "run_blazer_query"
      title "Run Blazer query"
      description <<~DESCRIPTION.squish
        Runs a read-only PostgreSQL query in HCB's Blazer sandbox (same read-only database connection,
        statement timeout, rolled-back transaction, and audit log as Blazer).
        Always include a LIMIT for large tables; responses are also capped at `limit` rows
        (default #{DEFAULT_LIMIT}, max #{MAX_LIMIT}).
        Inspect schema with information_schema.tables and information_schema.columns.
      DESCRIPTION
      input_schema(
        properties: {
          sql: { type: "string", description: "The PostgreSQL query to execute in Blazer's sandbox." },
          data_source: { type: "string", description: "Blazer data source ID (default #{DEFAULT_DATA_SOURCE.inspect})." },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "Max rows to return (default #{DEFAULT_LIMIT}, max #{MAX_LIMIT})." }
        },
        required: ["sql"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, sql:, data_source: DEFAULT_DATA_SOURCE, limit: DEFAULT_LIMIT)
          # Like ApiAdminContext, ignore pretend_is_not_admin for API/MCP tokens.
          unless context.user.auditor?(override_pretend: true) && context.token.scopes.include?(McpController::BLAZER_SCOPE)
            raise Authz::Forbidden
          end

          sql = sql.to_s.strip
          raise InvalidArgument, "Provide a SQL query to run." if sql.blank?

          limit = limit.to_i
          raise InvalidArgument, "limit must be between 1 and #{MAX_LIMIT}." unless limit.between?(1, MAX_LIMIT)

          source = Blazer.data_sources.fetch(data_source.to_s, nil)
          raise InvalidArgument, "Unknown data_source: #{data_source.inspect}. Valid: #{Blazer.data_sources.keys.join(", ")}." unless source

          # config/blazer.yml falls back to DATABASE_URL when BLAZER_DATABASE_URL is unset.
          # Fail closed in production so LLM-generated SQL never runs on the read-write DB user.
          if Rails.env.production? && source.id == DEFAULT_DATA_SOURCE && ENV["BLAZER_DATABASE_URL"].blank?
            raise InvalidArgument, "Blazer MCP is unavailable because BLAZER_DATABASE_URL is not configured."
          end

          if Rails.cache.increment("mcp_blazer_queries:#{context.user.id}", 1, expires_in: 1.minute).to_i > QUERIES_PER_MINUTE
            raise InvalidArgument, "You're running queries too quickly. Wait a minute and try again."
          end

          result = with_slot { Blazer::RunStatement.new.perform(Blazer::Statement.new(sql, source), user: context.user) }
          raise InvalidArgument, result.error if result.error.present?

          rows = result.rows.first(limit).map { |row| row.map { |v| serialize_value(v) } }
          { data_source: source.id, columns: result.columns, rows:, row_count: rows.size, total_rows: result.rows.size, truncated: result.rows.size > limit }
        rescue Blazer::Error => e
          raise InvalidArgument, e.message
        end

        def with_slot
          raise InvalidArgument, "HCB is busy running other Blazer queries. Try again in a few seconds." unless SLOTS.try_acquire

          begin
            yield
          ensure
            SLOTS.release
          end
        end

        def serialize_value(value)
          return value unless value.is_a?(String)
          return "<binary #{value.bytesize} bytes>" if value.encoding == Encoding::BINARY

          value.valid_encoding? ? value : value.scrub
        end

      end

    end
  end
end
