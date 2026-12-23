# frozen_string_literal: true

module AdminMcp
  module SqlReader
    class InvalidQuery < ArgumentError; end

    QUERY_HINT = "Use one read-only SELECT (optionally with non-recursive CTEs). Check list_sql_schema for supported tables and columns."

    TABLES = {
      "events"                     => %w[id name slug description public_message aasm_state created_at updated_at activated_at is_public],
      "ach_transfers"              => %w[id event_id amount aasm_state created_at approved_at],
      "disbursements"              => %w[id event_id source_event_id amount aasm_state transfer_type created_at],
      "canonical_transactions"     => %w[id hcb_code ledger_item_id memo amount_cents date created_at],
      "canonical_event_mappings"   => %w[id event_id canonical_transaction_id],
      "card_grants"                => %w[id event_id user_id stripe_card_id amount_cents status expiration_at purpose instructions
                                         category_lock merchant_lock banned_categories banned_merchants keyword_lock one_time_use
                                         pre_authorization_required created_at updated_at],
      "reimbursement_reports"      => %w[id event_id user_id aasm_state currency created_at updated_at submitted_at reimbursed_at],
      "donations"                  => %w[id event_id amount aasm_state anonymous created_at],
      "users"                      => %w[id access_level teenager cards_locked created_at updated_at],
      "checks"                     => %w[id amount payment_for aasm_state send_date exported_at approved_at created_at updated_at],
      "increase_checks"            => %w[id event_id amount payment_for aasm_state approved_at created_at updated_at],
      "ledger_items"               => %w[id amount_cents status datetime pending_at settled_at receipt_count receipt_required
                                         receipt_due_at marked_no_or_lost_receipt_at linked_object_type created_at updated_at],
      "hcb_codes"                  => %w[id hcb_code event_id ledger_item_id receipt_due_at receipt_resolved_at created_at updated_at],
      "stripe_cards"               => %w[id event_id stripe_cardholder_id stripe_status initially_activated spending_limit_amount
                                         spending_limit_interval created_at updated_at],
      "versions"                   => %w[id item_id item_type event whodunnit created_at changed_fields object_changes],
      "activities"                 => %w[id event_id key owner_id owner_type trackable_id trackable_type created_at updated_at],
      "event_applications"         => %w[id event_id user_id aasm_state name description funding_source teen_led website_url political_involvement
                                         political_description previously_applied planning_duration referrer referral_code submitted_at approved_at created_at updated_at],
      "tags"                       => %w[id event_id label emoji color sort_index created_at updated_at],
      "hcb_codes_tags"             => %w[hcb_code_id tag_id created_at updated_at],
      "ledger_items_tags"          => %w[ledger_item_id tag_id created_at updated_at],
      "event_groups"               => %w[id name user_id created_at updated_at],
      "event_group_memberships"    => %w[id event_group_id event_id created_at updated_at],
      "event_affiliations"         => %w[id affiliable_type affiliable_id name created_at updated_at],
      "referral_programs"          => %w[id name creator_id created_at updated_at],
      "referral_attributions"      => %w[id referral_link_id referral_program_id user_id user_session_id created_at updated_at],
      "invoices"                   => %w[id sponsor_id status subtotal total memo created_at updated_at],
      "contracts"                  => %w[id contractable_id contractable_type type aasm_state signed_at void_at created_at updated_at],
      "receipts"                   => %w[id user_id receiptable_id receiptable_type upload_method data_extracted created_at updated_at],
      "tax_forms"                  => %w[id legal_entity_id aasm_state form_type entity_type source sent_at completed_at created_at updated_at],
      "session_activity"           => %w[id user_id created_at updated_at expiration_at last_seen_at platform],
      "api_authorizations"         => %w[id user_id application_id last_used_at created_at scopes],
      "oauth_application_metadata" => %w[id name uid created_at],
    }.freeze
    METADATA_SOURCES = {
      "session_activity"           => "user_sessions",
      "api_authorizations"         => "api_tokens",
      "oauth_application_metadata" => "oauth_applications",
    }.freeze
    UNTRUSTED_COLUMNS = %w[name description memo purpose instructions content public_message title reason slug label emoji color funding_source payment_for
                           website_url political_description planning_duration referrer referral_code
                           category_lock merchant_lock banned_categories banned_merchants keyword_lock].freeze
    SIMPLE_NODES = %w[
      RawStmt Node String Integer Float Boolean A_Const A_Star Alias BoolExpr BooleanTest CaseExpr CaseWhen
      CoalesceExpr JoinExpr List NullTest RangeSubselect ResTarget RowExpr SQLValueFunction WithClause CommonTableExpr
    ].freeze
    FUNCTIONS = %w[abs avg count date_part date_trunc extract greatest least lower max min now nullif round sum upper].freeze
    NON_TEXT_AGGREGATES = %w[avg count sum].freeze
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
      columns = result.columns.values_at(*keep)
      truncated = result.rows.size > max_rows
      rows = result.rows.first(max_rows).map { |row| row.values_at(*keep) }
      {
        columns:, rows:, row_count: rows.size, truncated:,
        _untrusted_content_columns: untrusted_content_columns(parsed, result, keep),
        how_to_get_rest: ("Refine the query or page with an ORDER BY and OFFSET." if truncated)
      }
    rescue InvalidQuery
      raise
    rescue ArgumentError, PgQuery::ParseError, ActiveRecord::StatementInvalid
      raise InvalidQuery, QUERY_HINT
    end

    def untrusted_content_columns(parsed, result, keep)
      targets = {}
      cte_columns = parsed.tree.stmts.first.stmt.select_stmt.with_clause&.ctes&.map do |entry|
        entry.common_table_expr.aliascolnames.map { |name| name.string.sval }
      end || []
      aggregate_paths = Set.new
      dependencies = Hash.new { |hash, key| hash[key] = [] }
      parsed.walk! do |_parent, _field, node, location|
        index = location.rindex(:target_list)
        next unless index

        target = location.take(index + 3)
        targets[target] = node if node.is_a?(PgQuery::ResTarget) && location == target
        if node.is_a?(PgQuery::FuncCall) && NON_TEXT_AGGREGATES.include?(builtin_name(node.funcname))
          aggregate_paths << location
        elsif node.is_a?(PgQuery::ColumnRef) && !location.drop(target.length).include?(:subselect) &&
              aggregate_paths.none? { |path| location.take(path.length) == path }
          location.each_index do |position|
            next unless location[position] == :target_list

            dependencies[location.take(position + 3)] << node.fields.last.string&.sval
          end
        end
      end
      labels = UNTRUSTED_COLUMNS.to_set
      loop do
        size = labels.size
        targets.each do |path, target|
          next unless dependencies[path].any? { |name| labels.include?(name) }

          labels.add(target.name) if target.name.present?
          cte_index = path.index(:ctes)
          if cte_index && path[(cte_index + 3)...-3].all? { |part| %i[ctequery select_stmt larg rarg].include?(part) }
            column_alias = cte_columns.dig(path[cte_index + 1], path[-2])
            labels.add(column_alias) if column_alias
          end
        end
        break if size == labels.size
      end

      projections = targets.reject { |path, _target| path.include?(:from_clause) || path.include?(:with_clause) || path.count(:target_list) > 1 }
      output_positions = unless projections.values.any? { |target| target.val.column_ref&.fields&.last&.a_star }
                           projections.filter_map { |path, _target| path[-2] if dependencies[path].any? { |name| labels.include?(name) } }.to_set
                         end
      keep.filter_map do |index|
        name = result.columns.fetch(index)
        untrusted = output_positions ? output_positions.include?(index) : labels.include?(name)
        name if untrusted && %i[string text citext].include?(result.column_types[index]&.type)
      end.uniq
    end

    def validate_nodes!(parsed)
      tables = Set.new
      root = parsed.tree.stmts.first.stmt.select_stmt
      cte_names = root.with_clause&.ctes&.map { |entry| entry.common_table_expr&.ctename } || []
      raise ArgumentError if cte_names.any?(&:nil?) || root.with_clause&.recursive

      parsed.walk! do |_parent, _field, node, location|
        next if node.is_a?(Google::Protobuf::RepeatedField)

        case node
        when PgQuery::SelectStmt
          raise ArgumentError if node.into_clause || node.locking_clause.any? || node.values_lists.any?
          raise ArgumentError if node.with_clause && location != [:stmts, 0, :stmt, :select_stmt]
        when PgQuery::CommonTableExpr
          raise ArgumentError unless node.ctequery.select_stmt
        when PgQuery::SubLink
          raise ArgumentError unless node.sub_link_type == :EXPR_SUBLINK && node.subselect.select_stmt
        when PgQuery::RangeVar
          raise ArgumentError unless node.schemaname.empty? && node.catalogname.empty?

          alternative = METADATA_SOURCES.key(node.relname)
          raise InvalidQuery, "Use #{alternative} for permitted reporting metadata." if alternative

          cte_index = location.index(:ctes)
          visible_count = cte_index ? location.fetch(cte_index + 1) : cte_names.size
          next if cte_names.take(visible_count).include?(node.relname)

          raise ArgumentError unless TABLES.key?(node.relname)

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
        source = connection.quote_table_name(METADATA_SOURCES.fetch(table, table))
        projection = columns.map do |column|
          if table == "versions" && column == "changed_fields"
            "ARRAY(SELECT field FROM unnest(ARRAY['name', 'description', 'status', 'aasm_state', 'amount_cents', 'cards_locked', 'financially_frozen', 'transparent', 'demo_mode']) AS field WHERE jsonb_exists(CASE WHEN jsonb_typeof(object_changes) = 'object' THEN object_changes END, field)) AS changed_fields"
          elsif table == "versions" && column == "object_changes"
            safe_version_changes_projection
          elsif table == "session_activity" && column == "platform"
            <<~SQL.squish
              CASE WHEN os_info ~* '^(Android|iOS|iPadOS)( |$)' THEN 'mobile'
                   WHEN os_info ~* '^(Windows|macOS|Mac OS|Linux|Chrome OS)( |$)' THEN 'desktop'
                   ELSE 'unknown' END AS platform
            SQL
          elsif table == "event_applications" && column == "political_involvement"
            "COALESCE(political_description ~ '[^[:space:]]', FALSE) AS political_involvement"
          else
            connection.quote_column_name(column)
          end
        end.join(", ")
        "#{name} AS (SELECT #{projection} FROM public.#{source})"
      end
      ctes = "WITH #{projections.join(', ')} " if projections.any?

      connection.transaction do
        connection.execute("SET LOCAL TRANSACTION READ ONLY")
        connection.execute("SET LOCAL statement_timeout = '5000ms'")
        connection.execute("SET LOCAL search_path = pg_catalog, pg_temp")
        connection.exec_query("#{ctes}SELECT * FROM (#{sql}) AS admin_mcp_result LIMIT #{Integer(row_limit)}", "Admin MCP SQL")
      end
    end

    def safe_version_changes_projection
      <<~SQL.squish
        COALESCE((
          SELECT jsonb_object_agg(field, change)
          FROM (VALUES
            ('amount_cents', 'number'), ('cards_locked', 'boolean'), ('financially_frozen', 'boolean'),
            ('transparent', 'boolean'), ('demo_mode', 'boolean'), ('aasm_state', 'string'),
            ('status', 'string'), ('name', 'string')
          ) AS allowed(field, value_type)
          CROSS JOIN LATERAL (SELECT object_changes -> field AS change) AS version_change
          WHERE CASE WHEN jsonb_typeof(change) = 'array' THEN jsonb_array_length(change) = 2 ELSE false END
            AND jsonb_typeof(change -> 0) IN (value_type, 'null')
            AND jsonb_typeof(change -> 1) IN (value_type, 'null')
        ), '{}'::jsonb) AS object_changes
      SQL
    end

  end
end
