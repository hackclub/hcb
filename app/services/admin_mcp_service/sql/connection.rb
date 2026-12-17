# frozen_string_literal: true

module AdminMcpService
  module Sql
    # Dedicated hardened read-only PostgreSQL execution layer for Admin MCP.
    #
    # - Fails closed in all non-test environments if neither ADMIN_MCP_DATABASE_URL
    #   nor BLAZER_DATABASE_URL is configured (never silently falls back to the
    #   read-write DATABASE_URL).
    # - Always opens a read-only transaction with tight statement/lock timeouts,
    #   jit = off (prevents multi-second JIT stalls), and search_path = public.
    # - Always rolls back and runs DISCARD ALL before returning pooled connections
    #   so SET/PREPARE/session state cannot leak across callers.
    # - Executes statements through PG::Connection#exec_params (extended query
    #   protocol), which rejects multi-statement SQL at the PostgreSQL wire layer.
    module Connection
      class ConfigurationError < StandardError; end

      STATEMENT_TIMEOUT_MS = 30_000
      LOCK_TIMEOUT_MS = 2_000
      MAX_POOL_SIZE = [ENV.fetch("RAILS_MAX_THREADS", 3).to_i, 2].max

      @mutex = Mutex.new
      @pool = []
      @pool_url = nil

      class << self
        def configured_url
          ENV["ADMIN_MCP_DATABASE_URL"].presence || ENV["BLAZER_DATABASE_URL"].presence
        end

        def with_read_only_connection(&block)
          url = configured_url
          if url.blank?
            unless Rails.env.test?
              raise ConfigurationError,
                    "Admin MCP SQL is unavailable because ADMIN_MCP_DATABASE_URL (or BLAZER_DATABASE_URL) is not configured."
            end

            return with_test_savepoint(&block)
          end

          conn = checkout(url)
          begin
            conn.exec("BEGIN TRANSACTION READ ONLY")
            apply_session_guards(conn)
            yield conn
          ensure
            release(conn, url)
          end
        end

        def exec_params(sql, params = [])
          with_read_only_connection do |conn|
            conn.exec_params(sql, params)
          end
        end

        def reset_pool!
          @mutex.synchronize do
            @pool.each { |c| close_quietly(c) }
            @pool.clear
            @pool_url = nil
          end
        end

        private

        # In RSpec (use_transactional_fixtures = true), factories live inside an
        # uncommitted outer transaction on ActiveRecord::Base.connection. Running
        # inside a savepoint with SET LOCAL transaction_read_only = on keeps test
        # records visible while still enforcing PostgreSQL read-only protection.
        def with_test_savepoint
          ActiveRecord::Base.connection_pool.with_connection do |ar_conn|
            raw = ar_conn.raw_connection
            raw.exec("SAVEPOINT admin_mcp_ro")
            begin
              raw.exec("SET LOCAL transaction_read_only = on")
              apply_session_guards(raw)
              yield raw
            ensure
              begin
                raw.exec("ROLLBACK TO SAVEPOINT admin_mcp_ro")
                raw.exec("RELEASE SAVEPOINT admin_mcp_ro")
              rescue PG::Error
                nil
              end
            end
          end
        end

        def apply_session_guards(conn)
          conn.exec("SET LOCAL statement_timeout = '#{STATEMENT_TIMEOUT_MS}'")
          conn.exec("SET LOCAL lock_timeout = '#{LOCK_TIMEOUT_MS}'")
          conn.exec("SET LOCAL jit = off")
          conn.exec("SET LOCAL search_path = public")
        end

        def checkout(url)
          conn = @mutex.synchronize do
            if @pool_url != url
              @pool.each { |c| close_quietly(c) }
              @pool.clear
              @pool_url = url
            end
            @pool.pop
          end

          if conn && !conn.finished? && conn.status == PG::CONNECTION_OK
            return conn
          end

          close_quietly(conn) if conn
          new_conn = PG.connect(url)
          verify_read_only_role!(new_conn)
          new_conn
        rescue
          close_quietly(new_conn) if defined?(new_conn) && new_conn
          raise
        end

        def verify_read_only_role!(conn)
          row = conn.exec_params(<<~SQL, []).first
            SELECT
              rolsuper,
              pg_is_in_recovery() AS in_recovery,
              (
                has_table_privilege(current_user, 'public.events', 'INSERT') OR
                has_table_privilege(current_user, 'public.events', 'UPDATE') OR
                has_table_privilege(current_user, 'public.events', 'DELETE')
              ) AS can_write
            FROM pg_catalog.pg_roles
            WHERE rolname = current_user
          SQL

          is_super = [true, "t"].include?(row["rolsuper"])
          in_recovery = [true, "t"].include?(row["in_recovery"])
          can_write = [true, "t"].include?(row["can_write"])

          if is_super || (!in_recovery && can_write)
            raise ConfigurationError, "Admin MCP SQL refuses to connect with a superuser or writable primary role."
          end
        end

        def release(conn, url)
          return if conn.nil? || conn.finished?

          if conn.transaction_status != PG::PQTRANS_IDLE
            conn.exec("ROLLBACK")
          end
          conn.exec("DISCARD ALL")

          reused = false
          @mutex.synchronize do
            if @pool_url == url && @pool.size < MAX_POOL_SIZE
              @pool.push(conn)
              reused = true
            end
          end

          close_quietly(conn) unless reused
        rescue PG::Error
          close_quietly(conn)
        end

        def close_quietly(conn)
          conn.close unless conn.finished?
        rescue PG::Error
          nil
        end

      end

    end
  end
end
