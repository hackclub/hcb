# frozen_string_literal: true

require "pg_query"

module AdminMcpService
  module Sql
    # AST-level validator and column-projection rewriter for Admin MCP SQL.
    #
    # Enforces:
    # - Exactly one SELECT / WITH ... SELECT statement (no writes, DDL, SET, COMMIT,
    #   data-modifying CTEs, SELECT INTO, FOR UPDATE/SHARE, or TABLESAMPLE).
    # - Only catalog-allowlisted public tables (no pg_catalog, information_schema,
    #   or forbidden credential/auth tables).
    # - No dangerous, side-effect, filesystem, sleep, config, or dynamic-SQL functions.
    # - Rewrites every referenced table that has excluded columns into an inline
    #   RangeSubselect `(SELECT <allowed_cols> FROM public.<table>) AS <alias>` so
    #   forbidden/ciphertext/secret columns cannot be returned even via `SELECT *`
    #   or `row_to_json(t)`, and rejects explicit references to excluded columns.
    class Validator
      class ValidationError < StandardError; end

      Result = Data.define(:rewritten_sql, :referenced_tables)

      ALLOWED_PG_FUNCTIONS = Set.new(%w[
                                       pg_typeof
                                       pg_size_pretty
                                       pg_column_size
                                     ]).freeze

      FORBIDDEN_FUNCTIONS = Set.new(%w[
                                      set_config
                                      current_setting
                                      query_to_xml
                                      query_to_xml_and_xmlschema
                                      table_to_xml
                                      table_to_xml_and_xmlschema
                                      database_to_xml
                                      database_to_xml_and_xmlschema
                                      schema_to_xml
                                      schema_to_xml_and_xmlschema
                                      cursor_to_xml
                                      cursor_to_xmlschema
                                      xpath
                                      xpath_exists
                                      lo_import
                                      lo_export
                                      lo_get
                                      lo_put
                                      lo_from_bytea
                                      lo_create
                                      lo_unlink
                                      lo_open
                                      lo_read
                                      lo_write
                                      lo_lseek
                                      lo_lseek64
                                      lo_tell
                                      lo_tell64
                                      lo_truncate
                                      lo_truncate64
                                      nextval
                                      setval
                                      currval
                                      lastval
                                      txid_current
                                      txid_current_if_assigned
                                      dblink
                                      dblink_exec
                                      dblink_connect
                                      dblink_connect_u
                                      dblink_open
                                      dblink_fetch
                                      dblink_close
                                      dblink_disconnect
                                      dblink_send_query
                                      dblink_get_result
                                      dblink_is_busy
                                      dblink_cancel_query
                                      dblink_error_message
                                    ]).freeze

      FORBIDDEN_NODES = Set.new(%i[
                                  insert_stmt
                                  update_stmt
                                  delete_stmt
                                  merge_stmt
                                  create_stmt
                                  create_table_as_stmt
                                  drop_stmt
                                  alter_table_stmt
                                  grant_stmt
                                  revoke_stmt
                                  transaction_stmt
                                  variable_set_stmt
                                  variable_show_stmt
                                  copy_stmt
                                  call_stmt
                                  do_stmt
                                  execute_stmt
                                  prepare_stmt
                                  deallocate_stmt
                                  discard_stmt
                                  listen_stmt
                                  notify_stmt
                                  unlisten_stmt
                                  lock_stmt
                                  vacuum_stmt
                                  cluster_stmt
                                  reindex_stmt
                                  truncate_stmt
                                  refresh_mat_view_stmt
                                  range_table_sample
                                  locking_clause
                                ]).freeze

      ALLOWED_SCHEMAS = Set.new(["", "public"]).freeze
      ALLOWED_FUNC_SCHEMAS = Set.new(["", "public", "pg_catalog"]).freeze

      def self.validate_and_rewrite(sql, column_lookup:)
        new(sql, column_lookup:).validate_and_rewrite
      end

      def initialize(sql, column_lookup:)
        @sql = sql.to_s.strip
        @column_lookup = column_lookup
        @referenced_tables = Set.new
        @explicit_column_refs = []
      end

      def validate_and_rewrite
        raise ValidationError, "Provide a SQL query to run." if @sql.blank?

        parsed = parse!(@sql)
        stmts = parsed.tree.stmts
        raise ValidationError, "Only a single SELECT statement is allowed." unless stmts.size == 1

        root = stmts.first.stmt
        unless root.node == :select_stmt
          raise ValidationError, "Only read-only SELECT (or WITH ... SELECT) statements are allowed."
        end

        walk_message(root, Set.new)
        validate_explicit_column_refs!

        Result.new(rewritten_sql: parsed.deparse, referenced_tables: @referenced_tables.to_a.sort)
      end

      private

      def parse!(sql)
        PgQuery.parse(sql)
      rescue PgQuery::ParseError => e
        raise ValidationError, "SQL syntax error: #{e.message}"
      end

      def walk_message(msg, cte_names)
        return if msg.nil?

        if msg.is_a?(PgQuery::Node)
          handle_node(msg, cte_names)
          return
        end

        return unless msg.is_a?(Google::Protobuf::MessageExts)

        if msg.is_a?(PgQuery::SelectStmt)
          walk_select_stmt(msg, cte_names)
          return
        end

        msg.class.descriptor.each do |field|
          value = msg[field.name]
          walk_value(value, cte_names)
        end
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
        if stmt.into_clause.present?
          raise ValidationError, "SELECT INTO is not allowed."
        end
        if stmt.locking_clause.any?
          raise ValidationError, "Row locking clauses (FOR UPDATE / FOR SHARE) are not allowed."
        end

        scoped_ctes = outer_cte_names.dup
        if stmt.with_clause.present?
          recursive = stmt.with_clause.recursive
          stmt.with_clause.ctes.each do |cte_node|
            cte = cte_node.common_table_expr
            cte_name = cte.ctename.downcase
            scoped_ctes.add(cte_name) if recursive
            walk_message(cte.ctequery, scoped_ctes)
            scoped_ctes.add(cte_name)
          end
        end

        stmt.class.descriptor.each do |field|
          next if field.name == "with_clause"

          walk_value(stmt[field.name], scoped_ctes)
        end
      end

      def handle_node(node, cte_names)
        node_type = node.node
        return if node_type.nil?

        if FORBIDDEN_NODES.include?(node_type)
          raise ValidationError, "Disallowed SQL construct (#{node_type}). Only read-only SELECT queries are permitted."
        end

        case node_type
        when :range_var
          handle_range_var_node(node, cte_names)
        when :func_call
          handle_func_call(node.func_call, cte_names)
        when :column_ref
          handle_column_ref(node.column_ref)
        else
          walk_message(node.public_send(node_type), cte_names)
        end
      end

      def handle_range_var_node(node, cte_names)
        rv = node.range_var
        schema = rv.schemaname.to_s.downcase
        table = rv.relname.to_s.downcase

        unless ALLOWED_SCHEMAS.include?(schema)
          raise ValidationError,
                "Schema '#{rv.schemaname}' cannot be queried. Use schema_overview and describe_table for schema metadata."
        end

        # Reference to an in-scope CTE (unqualified).
        return if schema.empty? && cte_names.include?(table)

        unless Catalog.allowed_table?(table)
          if Catalog.forbidden_table?(table)
            raise ValidationError, "Table '#{table}' is restricted and cannot be queried."
          end

          suggestions = Catalog.suggest_tables(table)
          hint = suggestions.any? ? " Did you mean: #{suggestions.join(", ")}?" : " Call schema_overview to list queryable tables."
          raise ValidationError, "Unknown or uncataloged table '#{table}'.#{hint}"
        end

        @referenced_tables.add(table)

        raw_columns = @column_lookup.call(table)
        allowed_cols = Catalog.allowed_columns(table, raw_columns)

        if allowed_cols.size < raw_columns.size
          rewrite_to_projected_subselect!(node, rv, table, allowed_cols)
        else
          rv.schemaname = "public"
        end
      end

      def rewrite_to_projected_subselect!(node, rv, table, allowed_cols)
        raise ValidationError, "Table '#{table}' has no queryable columns." if allowed_cols.empty?

        quoted_cols = allowed_cols.map { |c| %("#{c.gsub('"', '""')}") }.join(", ")
        quoted_table = %("public"."#{table.gsub('"', '""')}")
        subquery = PgQuery.parse("SELECT #{quoted_cols} FROM #{quoted_table}").tree.stmts.first.stmt
        alias_node = rv.alias || PgQuery::Alias.new(aliasname: table)

        node.range_subselect = PgQuery::RangeSubselect.new(subquery:, alias: alias_node)
      end

      def handle_func_call(func_call, cte_names)
        parts = func_call.funcname.filter_map { |n| n.node == :string ? n.string.sval.downcase : nil }
        schema = parts.size > 1 ? parts[0] : ""
        name = parts.last.to_s

        unless ALLOWED_FUNC_SCHEMAS.include?(schema)
          raise ValidationError, "Function '#{parts.join(".")}' is not allowed."
        end

        if FORBIDDEN_FUNCTIONS.include?(name) || (name.start_with?("pg_") && !ALLOWED_PG_FUNCTIONS.include?(name))
          raise ValidationError, "Function '#{name}' is not allowed in Admin MCP queries."
        end

        func_call.class.descriptor.each do |field|
          next if field.name == "funcname"

          walk_value(func_call[field.name], cte_names)
        end
      end

      def handle_column_ref(col_ref)
        fields = col_ref.fields
        return if fields.empty?

        # Normalize 3-part `public.table.col` -> `table.col` so rewritten
        # RangeSubselect aliases resolve cleanly.
        if fields.size == 3 &&
           fields[0].node == :string && fields[0].string.sval.casecmp?("public") &&
           fields[1].node == :string
          fields.delete_at(0)
        end

        last = fields.last
        return unless last.node == :string

        col_name = last.string.sval.downcase
        table_hint = fields.size >= 2 && fields[-2].node == :string ? fields[-2].string.sval.downcase : nil

        if col_name.end_with?("_ciphertext", "_bidx")
          raise ValidationError, "Column '#{col_name}' is restricted and cannot be queried."
        end

        @explicit_column_refs << [table_hint, col_name]
      end

      def validate_explicit_column_refs!
        @explicit_column_refs.each do |table_hint, col_name|
          if table_hint && Catalog.allowed_table?(table_hint)
            if Catalog.excluded_column?(table_hint, col_name)
              raise ValidationError, "Column '#{table_hint}.#{col_name}' is restricted and cannot be queried."
            end

            next
          end

          # Unqualified column or table alias (e.g. `d.stripe_client_secret`):
          # reject if any referenced table excludes this column name and no
          # referenced table has it as an allowed column.
          restricted_table = @referenced_tables.find { |t| Catalog.excluded_column?(t, col_name) }
          next unless restricted_table

          allowed_elsewhere = @referenced_tables.any? do |t|
            !Catalog.excluded_column?(t, col_name) && @column_lookup.call(t).include?(col_name)
          end
          unless allowed_elsewhere
            raise ValidationError, "Column '#{restricted_table}.#{col_name}' is restricted and cannot be queried."
          end
        end
      end

    end
  end
end
