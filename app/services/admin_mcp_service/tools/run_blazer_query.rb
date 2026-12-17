# frozen_string_literal: true

module AdminMcpService
  module Tools
    # Executes hardened read-only PostgreSQL queries for Admin MCP using
    # Blazer's read-only database URL (or ADMIN_MCP_DATABASE_URL) and logs
    # every query to Blazer::Audit.
    class RunBlazerQuery < MCP::Tool
      DEFAULT_LIMIT = 100
      MAX_LIMIT = 500
      MAX_RESPONSE_BYTES = 256.kilobytes
      QUERIES_PER_MINUTE = 30

      # Reserve at most ~1/3 of a Puma worker's threads (minimum 1 slot at the
      # default 3-thread worker size) so slow queries cannot starve web traffic.
      SLOTS = Concurrent::Semaphore.new([ENV.fetch("RAILS_MAX_THREADS", 3).to_i / 3, 1].max)

      tool_name "run_blazer_query"
      title "Run read-only SQL query"
      description <<~DESCRIPTION.squish
        Runs a single read-only PostgreSQL SELECT (or WITH ... SELECT) query against HCB's
        read-only database, audited in Blazer::Audit under your account. Always include a
        LIMIT for large tables; responses are also capped in PostgreSQL at `limit` rows
        (default #{DEFAULT_LIMIT}, max #{MAX_LIMIT}) and #{MAX_RESPONSE_BYTES / 1024} KiB.
        Inspect schema with information_schema.tables and information_schema.columns.
      DESCRIPTION
      input_schema(
        properties: {
          sql: { type: "string", description: "Single read-only PostgreSQL SELECT or WITH ... SELECT statement." },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "Max rows to return (default #{DEFAULT_LIMIT}, max #{MAX_LIMIT})." }
        },
        required: ["sql"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        def call(server_context:, sql:, limit: DEFAULT_LIMIT)
          token = server_context[:admin_token]
          user = server_context[:admin_user]

          unless AdminMcpController.usable_token?(token, required_scope: AdminMcpController::READ_SCOPE) && token.user_id == user&.id
            return error_response("You don't have permission to do that.")
          end

          limit = Integer(limit)
          return error_response("limit must be between 1 and #{MAX_LIMIT}.") unless limit.between?(1, MAX_LIMIT)

          sql = sql.to_s.strip
          return error_response("Provide a SQL query to run.") if sql.blank?

          result = with_slot do
            check_rate_limit!(user)
            execute_query(user:, sql:, limit:)
          end

          MCP::Tool::Response.new([{ type: "text", text: result.to_json }], structured_content: result)
        rescue ArgumentError, TypeError
          error_response("limit must be an integer between 1 and #{MAX_LIMIT}.")
        rescue SqlGuard::Error, Sql::Connection::ConfigurationError => e
          error_response(e.message)
        rescue PG::ReadOnlySqlTransaction
          error_response("Write operations are not permitted in read-only SQL queries.")
        rescue PG::QueryCanceled => e
          error_response("Query timed out after #{Sql::Connection::STATEMENT_TIMEOUT_MS / 1000}s. (#{e.message.strip})")
        rescue PG::Error => e
          error_response(e.message.strip)
        end

        private

        def execute_query(user:, sql:, limit:)
          pg_result = nil

          begin
            Sql::Connection.with_read_only_connection do |conn|
              column_cache = {}
              column_lookup = ->(table) { column_cache[table] ||= fetch_columns(conn, table) }

              rewritten = SqlGuard.validate_and_rewrite(sql, column_lookup:)
              wrapped = "SELECT * FROM (#{rewritten}) AS _admin_mcp_q LIMIT $1"
              pg_result = conn.exec_params(wrapped, [limit + 1])
            end
          ensure
            record_audit(user:, sql:)
          end

          build_response(pg_result, limit:)
        end

        def fetch_columns(conn, table)
          conn.exec_params(
            "SELECT column_name FROM information_schema.columns WHERE table_schema = 'public' AND table_name = $1 ORDER BY ordinal_position",
            [table]
          ).column_values(0)
        end

        def build_response(pg_result, limit:)
          columns = pg_result.fields
          ftypes = columns.each_index.map { |i| pg_result.ftype(i) }
          total_fetched = pg_result.ntuples
          candidate_count = [total_fetched, limit].min

          rows = []
          bytes = 0
          truncated_by_bytes = false

          candidate_count.times do |idx|
            row = columns.each_index.map { |col_idx| cast_value(pg_result.getvalue(idx, col_idx), ftypes[col_idx]) }
            row_bytes = row.to_json.bytesize
            if rows.any? && (bytes + row_bytes) > MAX_RESPONSE_BYTES
              truncated_by_bytes = true
              break
            end
            rows << row
            bytes += row_bytes
          end

          {
            columns:,
            rows:,
            row_count: rows.size,
            truncated: truncated_by_bytes || total_fetched > limit
          }
        end

        def cast_value(value, ftype)
          return nil if value.nil?

          case ftype
          when 16 then [true, "t"].include?(value)
          when 20, 21, 23 then value.is_a?(Integer) ? value : value.to_i
          when 700, 701 then value.to_f
          when 17
            raw = value.encoding == Encoding::BINARY ? value : PG::Connection.unescape_bytea(value)
            "<binary #{raw.bytesize} bytes>"
          else
            return value unless value.is_a?(String)
            return "<binary #{value.bytesize} bytes>" if value.encoding == Encoding::BINARY

            value.valid_encoding? ? value : value.scrub
          end
        end

        def with_slot
          raise SqlGuard::Error, "HCB is busy running other Admin MCP queries. Try again in a few seconds." unless SLOTS.try_acquire

          begin
            yield
          ensure
            SLOTS.release
          end
        end

        def check_rate_limit!(user)
          if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)
            return if Rails.env.test?

            raise SqlGuard::Error, "Admin MCP SQL rate limiter is unavailable (cache store is disabled)."
          end

          count = begin
            Rails.cache.increment("admin_mcp_sql:#{user.id}", 1, expires_in: 1.minute)
          rescue
            nil
          end

          raise SqlGuard::Error, "Admin MCP SQL rate limiter is temporarily unavailable. Try again shortly." if count.nil?
          raise SqlGuard::Error, "You're running queries too quickly (limit #{QUERIES_PER_MINUTE}/minute). Wait a minute and try again." if count.to_i > QUERIES_PER_MINUTE
        end

        def record_audit(user:, sql:)
          Rails.error.handle do
            Blazer::Audit.create!(user:, statement: sql, data_source: "main")
          end
        end

        def error_response(message)
          MCP::Tool::Response.new([{ type: "text", text: message }], error: true)
        end

      end

    end
  end
end
