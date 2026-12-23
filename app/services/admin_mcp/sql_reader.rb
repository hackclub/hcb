# frozen_string_literal: true

module AdminMcp
  module SqlReader
    TABLES = {
      "events"                   => %w[id name slug aasm_state created_at activated_at is_public],
      "ach_transfers"            => %w[id event_id amount aasm_state created_at approved_at],
      "disbursements"            => %w[id event_id source_event_id amount aasm_state transfer_type created_at],
      "canonical_transactions"   => %w[id amount_cents date created_at],
      "canonical_event_mappings" => %w[id event_id canonical_transaction_id],
      "card_grants"              => %w[id event_id user_id amount_cents status expiration_at created_at],
      "reimbursement_reports"    => %w[id event_id user_id aasm_state currency created_at],
      "donations"                => %w[id event_id amount aasm_state anonymous created_at],
      "users"                    => %w[id access_level created_at],
    }.freeze
    SIMPLE_NODES = %w[
      RawStmt Node String Integer Float Boolean A_Const A_Star Alias BoolExpr BooleanTest CaseExpr CaseWhen
      CoalesceExpr JoinExpr NullTest RangeSubselect ResTarget SQLValueFunction
    ].freeze
    FUNCTIONS = %w[abs avg count date_part date_trunc extract greatest least lower max min nullif round sum upper].freeze
    OPERATORS = %w[= <> != < <= > >= + - * / % ~~ !~~ ~~* !~~*].freeze
    SAFE_TYPES = %w[bool date float4 float8 int2 int4 int8 numeric text timestamp timestamptz varchar].freeze

    module_function

    def authorize!(context)
      raise Authz::Forbidden unless context.staff_read? && context.connection.scoped_records.blank?
    end

    def schema
      TABLES.transform_values { |columns| columns.reject { |column| blocked_column?(column) } }
    end

    def query(sql, max_rows:)
      parsed = PgQuery.parse(sql)
      raise ArgumentError unless parsed.tree.stmts.size == 1 && parsed.tree.stmts.first.stmt.select_stmt

      tables = validate_nodes!(parsed)
      result = execute(parsed.deparse, tables:, row_limit: max_rows + 1)
      keep = result.columns.each_index.reject { |index| blocked_column?(result.columns[index]) }
      truncated = result.rows.size > max_rows
      rows = result.rows.first(max_rows).map { |row| row.values_at(*keep) }
      {
        columns: result.columns.values_at(*keep), rows:, row_count: rows.size, truncated:,
        how_to_get_rest: ("Refine the query or page with an ORDER BY and OFFSET." if truncated)
      }
    rescue PgQuery::ParseError, ActiveRecord::StatementInvalid
      raise ArgumentError, "Unsupported read-only SQL"
    end

    def validate_nodes!(parsed)
      tables = Set.new
      parsed.walk! do |node|
        next if node.is_a?(Google::Protobuf::RepeatedField)

        case node
        when PgQuery::SelectStmt
          raise ArgumentError if node.into_clause || node.with_clause || node.locking_clause.any? || node.values_lists.any?
        when PgQuery::RangeVar
          raise ArgumentError unless node.schemaname.empty? && node.catalogname.empty? && TABLES.key?(node.relname)

          tables << node.relname
        when PgQuery::ColumnRef
          raise ArgumentError if node.fields.any? { |field| field.string && blocked_column?(field.string.sval) }
        when PgQuery::FuncCall
          raise ArgumentError unless FUNCTIONS.include?(builtin_name(node.funcname))
        when PgQuery::TypeCast
          raise ArgumentError unless SAFE_TYPES.include?(builtin_name(node.type_name.names))
        when PgQuery::TypeName
          raise ArgumentError if node.setof || node.pct_type || node.array_bounds.any?
        when PgQuery::A_Expr
          validate_operator!(node.name)
        when PgQuery::SortBy
          validate_operator!(node.use_op)
        else
          raise ArgumentError unless SIMPLE_NODES.include?(node.class.name.delete_prefix("PgQuery::"))
        end
      end
      tables
    end

    def builtin_name(nodes)
      names = nodes.map { |node| node.string&.sval }
      names.last if names.size == 1 || (names.size == 2 && names.first == "pg_catalog")
    end

    def validate_operator!(nodes)
      return if nodes.empty? || (nodes.size == 1 && OPERATORS.include?(nodes.first.string&.sval))

      raise ArgumentError
    end

    def blocked_column?(name)
      Redactor.credential_field?(name) || Redactor.sensitive_field?(name)
    end

    def execute(sql, tables:, row_limit:)
      pool = ActiveRecord::Base.connection_pool
      pool.with_connection do |connection|
        if connection.transaction_open?
          separate = pool.new_connection
          begin
            return execute_in_transaction(separate, sql, tables:, row_limit:)
          ensure
            separate.disconnect!
          end
        end

        execute_in_transaction(connection, sql, tables:, row_limit:)
      end
    end

    def execute_in_transaction(connection, sql, tables:, row_limit:)
      projections = schema.slice(*tables).map do |table, columns|
        name = connection.quote_table_name(table)
        projection = columns.map { |column| connection.quote_column_name(column) }.join(", ")
        "#{name} AS (SELECT #{projection} FROM public.#{name})"
      end
      ctes = "WITH #{projections.join(', ')} " if projections.any?

      connection.transaction do
        connection.execute("SET LOCAL TRANSACTION READ ONLY")
        connection.execute("SET LOCAL statement_timeout = '5000ms'")
        connection.execute("SET LOCAL search_path = pg_catalog, pg_temp")
        connection.exec_query("#{ctes}SELECT * FROM (#{sql}) AS admin_mcp_result LIMIT #{Integer(row_limit)}", "Admin MCP SQL")
      end
    end

  end
end
