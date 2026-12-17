# frozen_string_literal: true

require "pg_query"

module AdminMcpService
  # AST-level validator and column-projection rewriter for Admin MCP SQL.
  #
  # - Allows only a single read-only SELECT / WITH ... SELECT statement.
  # - Blocks writes, DDL, SET, COMMIT, COPY, data-modifying CTEs, SELECT INTO,
  #   FOR UPDATE/SHARE, TABLESAMPLE, and dangerous/dynamic-SQL functions.
  # - Blocks credential/auth/session/OAuth/console tables and restricts schema
  #   metadata queries to information_schema.tables and information_schema.columns.
  # - Strips excluded/ciphertext/secret columns via inline RangeSubselect
  #   `(SELECT <allowed_cols> FROM public.<table>) AS <alias>` so even `SELECT *`
  #   and `row_to_json(...)` never return restricted columns.
  class SqlGuard
    class Error < StandardError; end

    FORBIDDEN_TABLES = Set.new(%w[
                                 action_mailbox_inbound_emails
                                 active_storage_blobs
                                 active_storage_variant_records
                                 api_tokens
                                 audits1984_audits
                                 console1984_commands
                                 console1984_sensitive_accesses
                                 console1984_sessions
                                 console1984_users
                                 login_attempts
                                 login_codes
                                 logins
                                 oauth_access_grants
                                 oauth_applications
                                 oauth_device_grants
                                 user_backup_codes
                                 user_email_updates
                                 user_sessions
                                 user_totps
                                 versions
                                 webauthn_credentials
                               ]).freeze

    FORBIDDEN_COLUMNS = {
      "ahoy_messages"       => Set.new(%w[content]).freeze,
      "ahoy_visits"         => Set.new(%w[visit_token visitor_token]).freeze,
      "donations"           => Set.new(%w[stripe_client_secret]).freeze,
      "g_suites"            => Set.new(%w[dkim_key verification_key]).freeze,
      "recurring_donations" => Set.new(%w[stripe_client_secret]).freeze,
      "users"               => Set.new(%w[webauthn_id]).freeze,
      "w9s"                 => Set.new(%w[url]).freeze
    }.freeze

    ALLOWED_INFO_SCHEMA_TABLES = Set.new(%w[tables columns]).freeze
    ALLOWED_FUNC_SCHEMAS = Set.new(["", "public", "pg_catalog"]).freeze

    # Explicit allowlist of safe read-only SQL functions. Using an allowlist
    # instead of a denylist prevents SPI/dynamic-SQL functions (such as ts_stat,
    # query_to_xml, dblink) and server/filesystem helpers from bypassing table
    # and column restrictions.
    ALLOWED_FUNCTIONS = Set.new(%w[
                                  abs age any_value array_agg array_append array_cat array_dims array_length
                                  array_lower array_position array_positions array_prepend array_remove
                                  array_replace array_to_string array_upper avg bit_and bit_or bit_xor
                                  bool_and bool_or btrim cardinality cbrt ceil ceiling char_length
                                  character_length coalesce concat concat_ws count cume_dist current_date
                                  current_time current_timestamp date_bin date_part date_trunc dense_rank
                                  div encode every exp extract first_value floor format generate_series
                                  generate_subscripts greatest hcb_code_type initcap isfinite
                                  json_array_elements json_array_elements_text json_array_length
                                  json_build_array json_build_object json_each json_each_text
                                  json_extract_path json_extract_path_text json_object_keys json_strip_nulls
                                  json_typeof jsonb_array_elements jsonb_array_elements_text
                                  jsonb_array_length jsonb_build_array jsonb_build_object jsonb_each
                                  jsonb_each_text jsonb_extract_path jsonb_extract_path_text
                                  jsonb_object_keys jsonb_path_exists jsonb_path_match jsonb_path_query
                                  jsonb_path_query_array jsonb_path_query_first jsonb_pretty
                                  jsonb_strip_nulls jsonb_typeof justify_days justify_hours justify_interval
                                  lag last_value lead least left length ln localtime localtimestamp log
                                  log10 lower lpad ltrim make_date make_interval make_time make_timestamp
                                  make_timestamptz max md5 min mod now nth_value ntile nullif octet_length
                                  overlay percent_rank percentile_cont percentile_disc pg_column_size
                                  pg_size_pretty pg_typeof pi position pow power quote_ident quote_literal
                                  rank regexp_count regexp_instr regexp_like regexp_match regexp_matches
                                  regexp_replace regexp_split_to_array regexp_split_to_table
                                  regexp_substr repeat replace reverse right round row_number row_to_json
                                  rpad rtrim sign split_part sqrt stddev stddev_pop stddev_samp string_agg
                                  string_to_array strpos substr substring sum timezone to_char to_date
                                  to_json to_jsonb to_number to_timestamp translate trim trunc unnest upper
                                  var_pop var_samp variance width_bucket
                                ]).freeze

    FORBIDDEN_NODES = Set.new(%i[
                                insert_stmt update_stmt delete_stmt merge_stmt create_stmt create_table_as_stmt
                                drop_stmt alter_table_stmt grant_stmt revoke_stmt transaction_stmt
                                variable_set_stmt variable_show_stmt copy_stmt call_stmt do_stmt execute_stmt
                                prepare_stmt deallocate_stmt discard_stmt listen_stmt notify_stmt unlisten_stmt
                                lock_stmt vacuum_stmt cluster_stmt reindex_stmt truncate_stmt
                                refresh_mat_view_stmt range_table_sample locking_clause
                              ]).freeze

    EMPTY_SET = Set.new.freeze

    class << self
      def validate_and_rewrite(sql, column_lookup:)
        new(sql, column_lookup:).validate_and_rewrite
      end

      def excluded_column?(table_name, column_name)
        table = table_name.to_s.downcase
        col = column_name.to_s.downcase

        col.end_with?("_ciphertext", "_bidx") ||
          FORBIDDEN_COLUMNS.fetch(table, EMPTY_SET).include?(col) ||
          secret_policy_columns.fetch(table, EMPTY_SET).include?(col)
      end

      def secret_policy_columns
        @secret_policy_columns ||= build_secret_policy_columns
      end

      private

      def build_secret_policy_columns
        Rails.application.eager_load! unless Rails.application.config.eager_load

        result = Hash.new { |h, k| h[k] = Set.new }
        ApplicationPolicy.descendants.each do |policy|
          next unless policy.name&.safe_constantize == policy

          secrets = policy.field_rules.select { |_field, rule| rule == :secret }.keys
          next if secrets.empty?

          model = begin
            policy.record_class
          rescue NameError
            next
          end
          next unless model.is_a?(Class) && model < ApplicationRecord && !model.abstract_class?

          secrets.each do |field|
            name = field.to_s
            result[model.table_name] << name
            result[model.table_name] << "#{name}_ciphertext"
            result[model.table_name] << "#{name}_bidx"
          end
        end
        result.transform_values(&:freeze).freeze
      end

    end

    def initialize(sql, column_lookup:)
      @sql = sql.to_s.strip
      @column_lookup = column_lookup
      @referenced_tables = Set.new
      @explicit_column_refs = []
    end

    def validate_and_rewrite
      raise Error, "Provide a SQL query to run." if @sql.blank?

      parsed = parse!(@sql)
      raise Error, "Only a single SELECT statement is allowed." unless parsed.tree.stmts.size == 1

      root = parsed.tree.stmts.first.stmt
      raise Error, "Only read-only SELECT (or WITH ... SELECT) statements are allowed." unless root.node == :select_stmt

      walk_message(root, Set.new)
      validate_explicit_column_refs!
      parsed.deparse
    end

    private

    def parse!(sql)
      PgQuery.parse(sql)
    rescue PgQuery::ParseError => e
      raise Error, "SQL syntax error: #{e.message}"
    end

    def walk_message(msg, cte_names)
      return if msg.nil?
      return handle_node(msg, cte_names) if msg.is_a?(PgQuery::Node)
      return unless msg.is_a?(Google::Protobuf::MessageExts)
      return walk_select_stmt(msg, cte_names) if msg.is_a?(PgQuery::SelectStmt)

      msg.class.descriptor.each { |field| walk_value(msg[field.name], cte_names) }
    end

    def walk_value(value, cte_names)
      case value
      when Google::Protobuf::RepeatedField, Array
        value.each { |item| walk_message(item, cte_names) }
      when Google::Protobuf::MessageExts
        walk_message(value, cte_names)
      end
    end

    def walk_select_stmt(stmt, outer_cte_names)
      raise Error, "SELECT INTO is not allowed." if stmt.into_clause.present?
      raise Error, "Row locking clauses (FOR UPDATE / FOR SHARE) are not allowed." if stmt.locking_clause.any?

      scoped_ctes = outer_cte_names.dup
      if stmt.with_clause.present?
        recursive = stmt.with_clause.recursive
        stmt.with_clause.ctes.each do |cte_node|
          cte = cte_node.common_table_expr
          name = cte.ctename.downcase
          scoped_ctes.add(name) if recursive
          walk_message(cte.ctequery, scoped_ctes)
          scoped_ctes.add(name)
        end
      end

      stmt.class.descriptor.each do |field|
        next if field.name == "with_clause"

        walk_value(stmt[field.name], scoped_ctes)
      end
    end

    def handle_node(node, cte_names)
      type = node.node
      return if type.nil?
      raise Error, "Disallowed SQL construct (#{type}). Only read-only SELECT queries are permitted." if FORBIDDEN_NODES.include?(type)

      case type
      when :range_var then handle_range_var_node(node, cte_names)
      when :func_call then handle_func_call(node.func_call, cte_names)
      when :column_ref then handle_column_ref(node.column_ref)
      else walk_message(node.public_send(type), cte_names)
      end
    end

    def handle_range_var_node(node, cte_names)
      rv = node.range_var
      schema = rv.schemaname.to_s.downcase
      table = rv.relname.to_s.downcase

      if schema == "information_schema"
        unless ALLOWED_INFO_SCHEMA_TABLES.include?(table)
          raise Error, "Only information_schema.tables and information_schema.columns may be queried."
        end

        return
      end

      raise Error, "Schema '#{rv.schemaname}' cannot be queried." unless schema.empty? || schema == "public"
      return if schema.empty? && cte_names.include?(table)
      raise Error, "Table '#{table}' is restricted and cannot be queried." if FORBIDDEN_TABLES.include?(table)

      @referenced_tables.add(table)
      raw_columns = @column_lookup.call(table)
      # Reject tables that don't exist in `public` so unqualified catalog names
      # (e.g. `pg_settings`, `pg_stat_activity`) cannot resolve via pg_catalog.
      raise Error, "Unknown table '#{table}'." if raw_columns.empty?

      allowed = raw_columns.reject { |col| self.class.excluded_column?(table, col) }
      if allowed.size < raw_columns.size
        raise Error, "Table '#{table}' has no queryable columns." if allowed.empty?

        quoted_cols = allowed.map { |c| %("#{c.gsub('"', '""')}") }.join(", ")
        quoted_table = %("public"."#{table.gsub('"', '""')}")
        subquery = PgQuery.parse("SELECT #{quoted_cols} FROM #{quoted_table}").tree.stmts.first.stmt
        node.range_subselect = PgQuery::RangeSubselect.new(subquery:, alias: rv.alias || PgQuery::Alias.new(aliasname: table))
      else
        rv.schemaname = "public"
      end
    end

    def handle_func_call(func_call, cte_names)
      parts = func_call.funcname.filter_map { |n| n.node == :string ? n.string.sval.downcase : nil }
      schema = parts.size > 1 ? parts[0] : ""
      name = parts.last.to_s

      raise Error, "Function '#{parts.join(".")}' is not allowed." unless ALLOWED_FUNC_SCHEMAS.include?(schema)
      raise Error, "Function '#{name}' is not allowed." unless ALLOWED_FUNCTIONS.include?(name)

      func_call.class.descriptor.each do |field|
        next if field.name == "funcname"

        walk_value(func_call[field.name], cte_names)
      end
    end

    def handle_column_ref(col_ref)
      fields = col_ref.fields
      return if fields.empty?

      if fields.size == 3 && fields[0].node == :string && fields[0].string.sval.casecmp?("public") && fields[1].node == :string
        fields.delete_at(0)
      end

      last = fields.last
      return unless last.node == :string

      col_name = last.string.sval.downcase
      raise Error, "Column '#{col_name}' is restricted and cannot be queried." if col_name.end_with?("_ciphertext", "_bidx")

      table_hint = fields.size >= 2 && fields[-2].node == :string ? fields[-2].string.sval.downcase : nil
      @explicit_column_refs << [table_hint, col_name]
    end

    def validate_explicit_column_refs!
      @explicit_column_refs.each do |table_hint, col_name|
        if table_hint && @referenced_tables.include?(table_hint)
          raise Error, "Column '#{table_hint}.#{col_name}' is restricted and cannot be queried." if self.class.excluded_column?(table_hint, col_name)

          next
        end

        restricted = @referenced_tables.find { |t| self.class.excluded_column?(t, col_name) }
        next unless restricted

        allowed_elsewhere = @referenced_tables.any? do |t|
          !self.class.excluded_column?(t, col_name) && @column_lookup.call(t).include?(col_name)
        end
        raise Error, "Column '#{restricted}.#{col_name}' is restricted and cannot be queried." unless allowed_elsewhere
      end
    end

  end
end
