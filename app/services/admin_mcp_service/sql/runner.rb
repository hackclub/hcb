# frozen_string_literal: true

require "csv"

module AdminMcpService
  module Sql
    # Executes validated, read-only SQL queries for Admin MCP with:
    # - Per-worker concurrency cap (acquired before rate limiting so busy errors
    #   do not burn rate-limit quota)
    # - Fail-closed per-user rate limit
    # - AST validation + excluded-column RangeSubselect projection via PgQuery
    # - DB-enforced LIMIT/OFFSET via extended query protocol (exec_params)
    # - Compact CSV default (with json/ndjson options)
    # - Byte-capped cursor pagination (never silently truncates)
    # - DidYouMean suggestions on missing table/column errors
    class Runner
      DEFAULT_LIMIT = 100
      MAX_LIMIT = 500
      MAX_RESPONSE_BYTES = 512.kilobytes
      QUERIES_PER_MINUTE = 30
      FORMATS = %w[csv json ndjson].freeze

      # Reserve at most ~1/3 of a Puma worker's threads for ad-hoc admin SQL
      # (minimum 1 slot at the default 3-thread worker size) so slow queries
      # cannot starve normal web traffic.
      SLOTS = Concurrent::Semaphore.new([ENV.fetch("RAILS_MAX_THREADS", 3).to_i / 3, 1].max)

      Result = Data.define(
        :format,
        :columns,
        :data,
        :row_count,
        :byte_size,
        :has_more,
        :next_cursor,
        :truncated_by_bytes,
        :freshness,
        :referenced_tables
      )

      def self.run(user:, query:, format: "csv", limit: DEFAULT_LIMIT, cursor: nil)
        new(user:, query:, format:, limit:, cursor:).run
      end

      def initialize(user:, query:, format:, limit:, cursor:)
        @user = user
        @query = query.to_s.strip
        @format = format.to_s.downcase.presence || "csv"
        @limit = limit
        @cursor = cursor.presence
      end

      def run
        offset, limit, format = resolve_pagination!

        with_slot do
          check_rate_limit!

          Connection.with_read_only_connection do |conn|
            column_cache = {}
            column_lookup = ->(table) { column_cache[table] ||= Metadata.raw_columns_for(table, conn:) }

            validated = Validator.validate_and_rewrite(@query, column_lookup:)
            wrapped_sql = "SELECT * FROM (#{validated.rewritten_sql}) AS _admin_mcp_q LIMIT $1 OFFSET $2"

            pg_result = execute_with_hints!(conn, wrapped_sql, [limit + 1, offset], validated.referenced_tables, column_cache)
            freshness = Metadata.freshness(conn)

            build_result(pg_result, offset:, limit:, format:, freshness:, referenced_tables: validated.referenced_tables)
          end
        end
      rescue Validator::ValidationError, Cursor::InvalidCursor, Connection::ConfigurationError => e
        raise InvalidArgument, e.message
      end

      private

      def resolve_pagination!
        raise InvalidArgument, "Provide a SQL query to run." if @query.blank?

        if @cursor
          decoded = Cursor.decode(@cursor, sql: @query, user_id: @user.id)
          return [decoded[:offset], decoded[:limit], decoded[:format]]
        end

        limit = @limit.nil? ? DEFAULT_LIMIT : Integer(@limit)
        unless limit.between?(1, MAX_LIMIT)
          raise InvalidArgument, "limit must be between 1 and #{MAX_LIMIT}."
        end

        unless FORMATS.include?(@format)
          raise InvalidArgument, "Unknown format #{@format.inspect}. Valid formats: #{FORMATS.join(", ")}."
        end

        [0, limit, @format]
      rescue ArgumentError, TypeError
        raise InvalidArgument, "limit must be an integer between 1 and #{MAX_LIMIT}."
      end

      def with_slot
        raise InvalidArgument, "HCB is busy running other Admin MCP queries. Try again in a few seconds." unless SLOTS.try_acquire

        begin
          yield
        ensure
          SLOTS.release
        end
      end

      def check_rate_limit!
        if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)
          return if Rails.env.test?

          raise InvalidArgument, "Admin MCP SQL rate limiter is unavailable (cache store is disabled)."
        end

        count = begin
          Rails.cache.increment("admin_mcp_sql:#{@user.id}", 1, expires_in: 1.minute)
        rescue
          nil
        end

        if count.nil?
          raise InvalidArgument, "Admin MCP SQL rate limiter is temporarily unavailable. Try again shortly."
        end

        if count.to_i > QUERIES_PER_MINUTE
          raise InvalidArgument, "You're running queries too quickly (limit #{QUERIES_PER_MINUTE}/minute). Wait a minute and try again."
        end
      end

      def execute_with_hints!(conn, wrapped_sql, params, referenced_tables, column_cache)
        conn.exec_params(wrapped_sql, params)
      rescue PG::UndefinedColumn => e
        missing = e.message[/column (?:\w+\.)?"?([^"\s]+)"? does not exist/i, 1]
        hint = column_hint(missing, referenced_tables, column_cache)
        raise InvalidArgument, "#{e.message.strip}#{hint}"
      rescue PG::UndefinedTable => e
        missing = e.message[/relation "(?:[^"]+\.)?([^"]+)" does not exist/i, 1]
        suggestions = missing ? Catalog.suggest_tables(missing) : []
        hint = suggestions.any? ? " Did you mean: #{suggestions.join(", ")}?" : " Call schema_overview to list queryable tables."
        raise InvalidArgument, "#{e.message.strip}#{hint}"
      rescue PG::QueryCanceled => e
        raise InvalidArgument, "Query timed out after #{Connection::STATEMENT_TIMEOUT_MS / 1000}s. Add tighter filters or a smaller LIMIT. (#{e.message.strip})"
      rescue PG::ReadOnlySqlTransaction
        raise InvalidArgument, "Write operations are not permitted in read-only SQL queries."
      rescue PG::Error => e
        raise InvalidArgument, e.message.strip
      end

      def column_hint(missing, referenced_tables, column_cache)
        return "" if missing.blank? || referenced_tables.empty?

        available = referenced_tables.flat_map { |t| Catalog.allowed_columns(t, column_cache.fetch(t, [])) }.uniq
        suggestions = Catalog.suggest_columns(missing, available)
        if suggestions.any?
          " Did you mean: #{suggestions.join(", ")}? Call describe_table to inspect exact columns."
        else
          " Call describe_table(#{referenced_tables.first.inspect}) to inspect exact columns."
        end
      end

      def build_result(pg_result, offset:, limit:, format:, freshness:, referenced_tables:)
        columns = pg_result.fields
        ftypes = columns.each_index.map { |col_idx| pg_result.ftype(col_idx) }
        total_fetched = pg_result.ntuples
        candidate_count = [total_fetched, limit].min

        serialized_rows = []
        byte_size = 0
        truncated_by_bytes = false

        # Reserve header bytes for CSV.
        header_csv = format == "csv" ? CSV.generate_line(columns) : ""
        byte_size += header_csv.bytesize

        candidate_count.times do |idx|
          row_values = columns.each_index.map do |col_idx|
            cast_value(pg_result.getvalue(idx, col_idx), ftypes[col_idx], format:)
          end
          chunk = encode_row(format, columns, row_values)

          if serialized_rows.any? && (byte_size + chunk.bytesize) > MAX_RESPONSE_BYTES
            truncated_by_bytes = true
            break
          end

          serialized_rows << [row_values, chunk]
          byte_size += chunk.bytesize
        end

        returned_count = serialized_rows.size
        has_more = truncated_by_bytes || total_fetched > limit
        next_cursor = if has_more && returned_count.positive?
                        Cursor.encode(sql: @query, offset: offset + returned_count, limit:, format:, user_id: @user.id)
                      end

        data = assemble_output(format, header_csv, columns, serialized_rows)

        Result.new(
          format:,
          columns:,
          data:,
          row_count: returned_count,
          byte_size: data.is_a?(String) ? data.bytesize : data.to_json.bytesize,
          has_more:,
          next_cursor:,
          truncated_by_bytes:,
          freshness:,
          referenced_tables:
        )
      end

      def encode_row(format, columns, row_values)
        case format
        when "csv"
          CSV.generate_line(row_values)
        when "ndjson"
          "#{columns.zip(row_values).to_h.to_json}\n"
        when "json"
          "#{columns.zip(row_values).to_h.to_json},"
        end
      end

      def assemble_output(format, header_csv, columns, serialized_rows)
        case format
        when "csv"
          header_csv + serialized_rows.map(&:last).join
        when "ndjson"
          serialized_rows.map(&:last).join
        when "json"
          serialized_rows.map { |row_values, _| columns.zip(row_values).to_h }
        end
      end

      def cast_value(value, ftype, format:)
        return nil if value.nil?

        case ftype
        when 16 # bool
          [true, "t"].include?(value)
        when 20, 21, 23 # int8, int2, int4
          value.is_a?(Integer) ? value : value.to_i
        when 700, 701 # float4, float8
          value.to_f
        when 17 # bytea
          bytes = value.encoding == Encoding::BINARY ? value : PG::Connection.unescape_bytea(value)
          "<binary #{bytes.bytesize} bytes>"
        when 114, 3802 # json, jsonb
          if format == "csv"
            value.is_a?(String) ? sanitize_string(value) : value.to_json
          else
            value.is_a?(String) ? JSON.parse(value) : value
          end
        else
          sanitize_string(value)
        end
      rescue JSON::ParserError
        sanitize_string(value)
      end

      def sanitize_string(value)
        return value unless value.is_a?(String)
        return "<binary #{value.bytesize} bytes>" if value.encoding == Encoding::BINARY

        value.valid_encoding? ? value : value.scrub
      end

    end
  end
end
