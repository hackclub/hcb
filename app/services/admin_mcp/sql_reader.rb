# frozen_string_literal: true

module AdminMcp
  module SqlReader
    class InvalidQuery < ArgumentError; end
    class QueryTimeout < StandardError; end

    QUERY_HINT = "Use one read-only SELECT over the tables and columns in list_sql_schema, with built-in reporting functions."

    TABLES = {
      "events"                         => %w[id name slug description public_message aasm_state created_at updated_at activated_at is_public],
      "ach_transfers"                  => %w[id event_id amount aasm_state created_at approved_at],
      "wires"                          => %w[id event_id amount_cents currency aasm_state created_at approved_at],
      "wise_transfers"                 => %w[id event_id amount_cents currency quoted_usd_amount_cents usd_amount_cents aasm_state created_at approved_at sent_at],
      "paypal_transfers"               => %w[id event_id amount_cents aasm_state created_at approved_at],
      "check_deposits"                 => %w[id event_id amount_cents increase_status created_at updated_at],
      "sponsors"                       => %w[id event_id name created_at updated_at],
      "disbursements"                  => %w[id event_id source_event_id amount aasm_state transfer_type created_at],
      "canonical_transactions"         => %w[id hcb_code ledger_item_id memo amount_cents date created_at],
      "canonical_pending_transactions" => %w[id ledger_item_id hcb_code memo custom_memo amount_cents date fee_waived fronted
                                             check_deposit_id increase_check_id paypal_transfer_id wire_id wise_transfer_id created_at updated_at],
      "canonical_event_mappings"       => %w[id event_id canonical_transaction_id],
      "raw_stripe_transactions"        => %w[id amount_cents date_posted created_at updated_at],
      "card_grants"                    => %w[id event_id user_id stripe_card_id amount_cents status expiration_at purpose instructions
                                             category_lock merchant_lock banned_categories banned_merchants keyword_lock one_time_use
                                             pre_authorization_required created_at updated_at],
      "reimbursement_reports"          => %w[id event_id user_id aasm_state currency created_at updated_at submitted_at reimbursed_at],
      "reimbursement_expenses"         => %w[id reimbursement_report_id expense_number aasm_state amount_cents memo description transaction_category_slug
                                             approved_at created_at updated_at deleted_at],
      "fees"                           => %w[id event_id canonical_event_mapping_id amount_cents_as_decimal event_sponsorship_fee memo reason created_at updated_at],
      "donations"                      => %w[id event_id amount aasm_state anonymous created_at],
      "recurring_donations"            => %w[id event_id amount anonymous stripe_status created_at updated_at canceled_at],
      "g_suites"                       => %w[id event_id domain aasm_state max_accounts created_at updated_at deleted_at],
      "announcements"                  => %w[id event_id author_id title aasm_state published_at created_at updated_at deleted_at],
      "documents"                      => %w[id event_id user_id name category aasm_state created_at updated_at archived_at deleted_at],
      "organizer_positions"            => %w[id event_id user_id role created_at updated_at deleted_at],
      "organizer_position_invites"     => %w[id event_id user_id sender_id role accepted_at cancelled_at rejected_at created_at updated_at deleted_at],
      "users"                          => %w[id access_level teenager cards_locked created_at updated_at],
      "checks"                         => %w[id amount payment_for aasm_state send_date exported_at approved_at created_at updated_at],
      "increase_checks"                => %w[id event_id amount payment_for aasm_state approved_at created_at updated_at],
      "ledger_items"                   => %w[id amount_cents status datetime pending_at settled_at receipt_count receipt_required
                                             receipt_due_at marked_no_or_lost_receipt_at linked_object_type created_at updated_at],
      "ledgers"                        => %w[id event_id card_grant_id primary created_at updated_at],
      "ledger_mappings"                => %w[id ledger_id ledger_item_id on_primary_ledger pinned_at created_at updated_at],
      "hcb_codes"                      => %w[id hcb_code event_id ledger_item_id receipt_due_at receipt_resolved_at created_at updated_at],
      "stripe_cards"                   => %w[id event_id stripe_cardholder_id stripe_status initially_activated spending_limit_amount
                                             spending_limit_interval created_at updated_at],
      "versions"                       => %w[id item_id item_type event whodunnit created_at changed_fields object_changes],
      "activities"                     => %w[id event_id key owner_id owner_type trackable_id trackable_type created_at updated_at],
      "event_applications"             => %w[id event_id user_id aasm_state name description funding_source teen_led website_url political_involvement
                                             political_description previously_applied planning_duration referrer referral_code submitted_at approved_at created_at updated_at],
      "tags"                           => %w[id event_id label emoji color sort_index created_at updated_at],
      "hcb_codes_tags"                 => %w[hcb_code_id tag_id created_at updated_at],
      "ledger_items_tags"              => %w[ledger_item_id tag_id created_at updated_at],
      "event_groups"                   => %w[id name user_id created_at updated_at],
      "event_group_memberships"        => %w[id event_group_id event_id created_at updated_at],
      "event_affiliations"             => %w[id affiliable_type affiliable_id name created_at updated_at],
      "referral_programs"              => %w[id name creator_id created_at updated_at],
      "referral_attributions"          => %w[id referral_link_id referral_program_id user_id user_session_id created_at updated_at],
      "invoices"                       => %w[id sponsor_id status subtotal total memo created_at updated_at],
      "contracts"                      => %w[id contractable_id contractable_type type aasm_state signed_at void_at created_at updated_at],
      "receipts"                       => %w[id user_id receiptable_id receiptable_type upload_method data_extracted created_at updated_at],
      "tax_forms"                      => %w[id legal_entity_id aasm_state form_type entity_type source sent_at completed_at created_at updated_at],
      "session_activity"               => %w[id user_id created_at updated_at expiration_at last_seen_at platform],
      "api_authorizations"             => %w[id user_id application_id last_used_at created_at scopes],
      "oauth_application_metadata"     => %w[id name uid created_at],
    }.freeze
    METADATA_SOURCES = {
      "session_activity"           => "user_sessions",
      "api_authorizations"         => "api_tokens",
      "oauth_application_metadata" => "oauth_applications",
    }.freeze
    UNTRUSTED_COLUMNS = %w[name description memo custom_memo purpose instructions content public_message title reason slug label emoji color domain funding_source payment_for
                           website_url political_description planning_duration referrer referral_code
                           category_lock merchant_lock banned_categories banned_merchants keyword_lock].freeze
    TABLE_FUNCTIONS = {
      "json_each" => %w[key value], "json_each_text" => %w[key value],
      "jsonb_each" => %w[key value], "jsonb_each_text" => %w[key value],
      "json_array_elements" => %w[value], "json_array_elements_text" => %w[value],
      "jsonb_array_elements" => %w[value], "jsonb_array_elements_text" => %w[value],
      "json_object_keys" => %w[json_object_keys], "jsonb_object_keys" => %w[jsonb_object_keys],
      "jsonb_path_query" => %w[jsonb_path_query], "jsonb_path_query_tz" => %w[jsonb_path_query_tz],
      "unnest" => %w[unnest], "generate_series" => %w[generate_series],
      "string_to_table" => %w[string_to_table],
    }.freeze
    JSON_INSPECTION_FUNCTIONS = %w[
      json_typeof jsonb_typeof json_array_length jsonb_array_length jsonb_exists jsonb_exists_any jsonb_exists_all
      jsonb_path_exists jsonb_path_exists_tz jsonb_path_match jsonb_path_match_tz
    ].freeze
    BLOCKED_BUILTIN_FAMILIES = /\A(?:pg_|lo_|dblink|txid_|inet_|file_|brin|gin_|gist_|binary_upgrade_|to_reg|reg(?:class|collation|namespace|oper|proc|role|type)|has_.*_privilege\z|.*_description\z|.*_to_xml(?:schema|_and_xmlschema)?\z|.*_handler\z|ri_fkey_)/i
    BLOCKED_BUILTINS = %w[
      amvalidate current_catalog current_database current_query current_role current_schema current_schemas current_setting
      current_user currtid2 currval getdatabaseencoding getpgusername lastval loread lowrite nextval
      row_security_active session_user set_config setseed setval ts_stat user version
    ].freeze
    BLOCKED_SQL_VALUES = %i[
      SVFOP_CURRENT_CATALOG SVFOP_CURRENT_ROLE SVFOP_CURRENT_SCHEMA SVFOP_CURRENT_USER SVFOP_SESSION_USER SVFOP_USER
    ].freeze
    NON_CONTENT_FUNCTIONS = (%w[
      abs avg count date_part date_trunc extract now round sum row_number rank dense_rank percent_rank cume_dist ntile
      bool_and bool_or every length char_length character_length octet_length bit_length strpos position
      array_length array_lower array_upper cardinality array_position array_positions regexp_count regexp_instr
      md5 overlaps starts_with
    ] + JSON_INSPECTION_FUNCTIONS).freeze
    PREDICATE_OPERATORS = %w[= <> != < <= > >= ~~ !~~ ~~* !~~* ~ !~ ~* !~* @> <@ ? ?| ?& @? @@ &&].freeze
    HISTORY_FIELDS = {
      "amount_cents" => "number", "cards_locked" => "boolean", "financially_frozen" => "boolean",
      "transparent" => "boolean", "demo_mode" => "boolean", "aasm_state" => "string",
      "status" => "string", "name" => "string", "description" => "string",
    }.freeze
    HISTORY_KEY_OPERATORS = %w[? -> ->>].freeze
    HISTORY_PATH_OPERATORS = %w[#> #>>].freeze
    HISTORY_KEYS_OPERATORS = %w[?| ?&].freeze
    MAX_RESULT_BYTES = 1.megabyte
    RESULT_SIZE_ERROR = "SQL results exceed the 1 MiB limit. Select fewer columns, aggregate, or use a smaller row limit."
    OVERSIZE_RESULT_MARKER = "admin_mcp_result_too_large"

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

      select = parsed.tree.stmts.first.stmt.select_stmt
      if normalize_literal_targets!(select) | normalize_composite_targets!(select)
        sql = parsed.deparse
        parsed = PgQuery.parse(sql)
      end
      tables = validate_nodes!(parsed)
      select_columns(parsed.tree.stmts.first.stmt.select_stmt, {}, [], history: true) if tables.include?("versions")
      statement = parsed.tree.stmts.first
      length = statement.stmt_len.nonzero? || sql.bytesize - statement.stmt_location
      result = execute(sql.byteslice(statement.stmt_location, length), row_limit: max_rows + 1)
      columns = result.columns
      truncated = result.rows.size > max_rows
      rows = result.rows.first(max_rows)
      payload = {
        columns:, rows:, row_count: rows.size, truncated:,
        _untrusted_content_columns: untrusted_content_columns(parsed, result),
        how_to_get_rest: ("Refine the query or page with an ORDER BY and OFFSET." if truncated)
      }
      notices = []
      wildcard = false
      parsed.walk! { |_parent, _field, node, _location| wildcard = true if node.is_a?(PgQuery::A_Star) }
      notices << "Wildcard selections return the curated columns listed in list_sql_schema, not every column in the underlying tables." if wildcard
      if wildcard
        connection_pool = ActiveRecord::Base.connection_pool
        omitted = connection_pool.with_connection do |connection|
          tables.sort.filter_map do |table|
            source = METADATA_SOURCES.fetch(table, table)
            columns = connection.schema_cache.columns("public.#{source}").map(&:name)
            excluded = (columns - schema.fetch(table)).reject { |column| blocked_column?(column) }
            "#{table}: #{excluded.join(', ')}" if excluded.any?
          end
        end
        notices << "Omitted reporting columns (protected fields not listed): #{omitted.join('; ')}." if omitted.any?
      end
      if tables.include?("versions")
        notices << "versions.object_changes includes only two-value changes of supported types for: #{HISTORY_FIELDS.keys.join(', ')}. Other keys and values are omitted, including when inspecting keys dynamically. Missing keys or zero matches do not establish that those changes never occurred."
      end
      payload[:_projection_notice] = notices.join(" ") if notices.any?
      raise InvalidQuery, RESULT_SIZE_ERROR if payload.to_json.bytesize > MAX_RESULT_BYTES

      payload
    rescue InvalidQuery
      raise
    rescue ActiveRecord::QueryCanceled, PG::QueryCanceled
      raise QueryTimeout
    rescue ActiveRecord::StatementInvalid => error
      raise QueryTimeout if error.cause.is_a?(PG::QueryCanceled)
      if error.cause.is_a?(PG::InvalidTextRepresentation) && error.cause.message.include?(%("#{OVERSIZE_RESULT_MARKER}"))
        raise InvalidQuery, RESULT_SIZE_ERROR
      end

      raise InvalidQuery, QUERY_HINT
    rescue ArgumentError, PgQuery::ParseError
      raise InvalidQuery, QUERY_HINT
    end

    def normalize_literal_targets!(select)
      changed = false
      select.target_list.each do |entry|
        target = entry.res_target
        indirection = target&.val&.a_indirection
        next unless indirection&.indirection&.size == 1

        field = indirection.indirection.first.string&.sval
        argument = indirection.arg
        cast = argument.type_cast
        row = argument.row_expr
        if field == "length" && cast&.arg&.a_const&.sval &&
           cast.type_name.names.map { |name| name.string&.sval } == ["text"] && cast.type_name.typmods.empty? && cast.type_name.array_bounds.empty?
          name = PgQuery::Node.new(string: PgQuery::String.new(sval: "length"))
          target.val = PgQuery::Node.new(func_call: PgQuery::FuncCall.new(funcname: [name], args: [argument]))
        elsif row && field&.match?(/\Af[1-9][0-9]*\z/) && row.args.all?(&:a_const)
          value = row.args.to_a[field.delete_prefix("f").to_i - 1]
          next unless value

          target.val = value
          target.name = field if target.name.empty?
        elsif curated_record_field?(argument.func_call, field)
          reference = PgQuery::Node.new(string: PgQuery::String.new(sval: field))
          inner_target = PgQuery::Node.new(res_target: PgQuery::ResTarget.new(val: PgQuery::Node.new(
            column_ref: PgQuery::ColumnRef.new(fields: [reference])
          )))
          function = PgQuery::Node.new(range_function: PgQuery::RangeFunction.new(functions: [
                                                                                    PgQuery::Node.new(list: PgQuery::List.new(items: [argument, PgQuery::Node.new]))
                                                                                  ]))
          target.val = PgQuery::Node.new(sub_link: PgQuery::SubLink.new(sub_link_type: :EXPR_SUBLINK, subselect: PgQuery::Node.new(
            select_stmt: PgQuery::SelectStmt.new(target_list: [inner_target], from_clause: [function])
          )))
          target.name = field if target.name.empty?
        else
          next
        end
        changed = true
      end
      changed
    end

    def curated_record_field?(function, field)
      return false unless field && function && function.args.size == 2 &&
                          %w[json_populate_record jsonb_populate_record].include?(builtin_name(function.funcname))

      cast = function.args.first.type_cast
      return false unless cast&.arg&.a_const&.isnull && cast.type_name.typmods.empty? && cast.type_name.array_bounds.empty?

      names = cast.type_name.names.map { |name| name.string&.sval }
      return false unless names.size == 1 || (names.size == 2 && names.first == SqlBoundary::SCHEMA)

      schema.fetch(names.last, []).include?(field)
    end

    def normalize_composite_targets!(select)
      return false if select.with_clause

      sources = select.from_clause.flat_map { |source| composite_sources(source) }.group_by { |source| source.alias.aliasname }

      changed = false
      select.target_list.each do |entry|
        target = entry.res_target
        indirection = target&.val&.a_indirection
        reference = indirection&.arg&.column_ref
        next unless reference&.fields&.size == 1

        source = sources[reference.fields.first.string&.sval]
        next unless source&.one? && indirection.indirection.size == 1 &&
                    schema.fetch(source.first.relname, []).include?(indirection.indirection.first.string&.sval)

        target.val = PgQuery::Node.new(column_ref: PgQuery::ColumnRef.new(fields: reference.fields.to_a + indirection.indirection.to_a))
        changed = true
      end
      changed
    end

    def composite_sources(source)
      table = source.range_var
      join = source.join_expr
      if table&.alias && table.alias.colnames.empty? && table.catalogname.empty? && table.schemaname.in?(["", SqlBoundary::SCHEMA])
        [table]
      elsif join && !join.alias
        composite_sources(join.larg) + composite_sources(join.rarg)
      else
        []
      end
    end

    def untrusted_content_columns(parsed, result)
      output = select_columns(parsed.tree.stmts.first.stmt.select_stmt, {}, [])
      result.columns.each_index.filter_map do |index|
        result.columns.fetch(index) if output.size != result.columns.size || output.fetch(index).last
      end.uniq
    end

    def select_columns(select, ctes, outer_scopes, history: false)
      if select.with_clause
        ctes = ctes.dup
        if select.with_clause.recursive
          select.with_clause.ctes.each do |entry|
            cte = entry.common_table_expr
            body = cte.ctequery.select_stmt
            columns = alias_columns(select_columns(body.larg || body, ctes, outer_scopes, history:), cte.aliascolnames)
            ctes[cte.ctename] = history ? columns : columns.map { |name, _| [name, true] }
          end
        end
        select.with_clause.ctes.each do |entry|
          cte = entry.common_table_expr
          ctes[cte.ctename] = alias_columns(select_columns(cte.ctequery.select_stmt, ctes, outer_scopes, history:), cte.aliascolnames)
        end
      end

      if select.values_lists.any?
        rows = select.values_lists.map { |entry| entry.list.items.to_a }
        return rows.first.each_index.map do |index|
          marked = rows.any? { |row| projected_expression?(row[index], ctes, outer_scopes, history:) }
          ["column#{index + 1}", marked]
        end
      end

      if select.larg
        left = select_columns(select.larg, ctes, outer_scopes, history:)
        right = select_columns(select.rarg, ctes, outer_scopes, history:)
        return left.zip(right).map { |(name, untrusted), other| [name, untrusted || other&.last] }
      end

      scope = { columns: [], relations: {} }
      select.from_clause.each do |source|
        relation = from_columns(source, ctes, [scope, *outer_scopes], history:)
        scope[:columns].concat(relation[:columns])
        scope[:relations].merge!(relation[:relations])
      end
      scopes = [scope, *outer_scopes]
      if history
        select.class.descriptor.each do |field|
          next if field.type != :message || %w[with_clause from_clause larg rarg].include?(field.name)

          validate_history_expression!(field.get(select), ctes, scopes)
        end
      end
      select.target_list.flat_map do |entry|
        target = entry.res_target
        fields = target.val.column_ref&.fields
        if fields&.last&.a_star
          fields.size == 1 ? scope[:columns] : scope[:relations].fetch(fields.first.string.sval, [])
        else
          [[target.name.presence || expression_name(target.val), projected_expression?(target.val, ctes, scopes, history:)]]
        end
      end
    end

    def from_columns(source, ctes, scopes, history: false)
      case source.node
      when :range_var
        table = source.range_var
        columns = (table.schemaname.empty? ? ctes : {}).fetch(table.relname) do
          schema.fetch(table.relname).map do |name|
            raw_history = table.relname == "versions" && name == "object_changes"
            [name, raw_history || (!history && UNTRUSTED_COLUMNS.include?(name))]
          end
        end
        columns = alias_columns(columns, table.alias.colnames) if table.alias
        { columns:, relations: { table.alias&.aliasname || table.relname => columns } }
      when :range_subselect
        subquery = source.range_subselect
        columns = select_columns(subquery.subquery.select_stmt, ctes, subquery.lateral ? scopes : scopes.drop(1), history:)
        columns = alias_columns(columns, subquery.alias.colnames) if subquery.alias
        { columns:, relations: subquery.alias ? { subquery.alias.aliasname => columns } : {} }
      when :range_function
        table = source.range_function
        columns = table.functions.flat_map do |entry|
          function, definitions = entry.list.items.to_a
          name = expression_name(function)
          validate_history_expression!(function, ctes, scopes, range: true) if history
          explicit = definitions.list&.items || table.coldeflist
          names = explicit.map { |column| column.column_def.colname }
          names = TABLE_FUNCTIONS.fetch(name, [name]) if names.empty?
          names.map { |column| [column, !history && untrusted_expression?(function, ctes, scopes)] }
        end
        if table.alias && columns.size == 1 && !table.is_rowsfrom && columns.first.first != "value"
          columns.first[0] = table.alias.aliasname
        end
        columns << ["ordinality", false] if table.ordinality
        columns = alias_columns(columns, table.alias.colnames) if table.alias
        name = table.alias&.aliasname || expression_name(table.functions.first.list.items.first)
        { columns:, relations: (name ? { name => columns } : {}) }
      when :range_table_sample
        from_columns(source.range_table_sample.relation, ctes, scopes, history:)
      when :join_expr
        join = source.join_expr
        left = from_columns(join.larg, ctes, scopes, history:)
        right = from_columns(join.rarg, ctes, [left, *scopes], history:)
        validate_history_expression!(join.quals, ctes, [left, right, *scopes]) if history
        columns = left[:columns] + right[:columns]
        using = if join.is_natural
                  left[:columns].map(&:first) & right[:columns].map(&:first)
                else
                  join.using_clause.map { |entry| entry.string.sval }
                end
        merged = using.map { |name| [name, columns.any? { |column, untrusted| column == name && untrusted }] }
        columns = merged + columns.reject { |name, _| using.include?(name) }
        if join.alias
          columns = alias_columns(columns, join.alias.colnames)
          { columns:, relations: { join.alias.aliasname => columns } }
        else
          relations = left[:relations].merge(right[:relations])
          relations[join.join_using_alias.aliasname] = merged if join.join_using_alias
          { columns:, relations: }
        end
      else
        { columns: [], relations: {} }
      end
    end

    def alias_columns(columns, aliases)
      columns.each_with_index.map { |(name, untrusted), index| [aliases[index]&.string&.sval || name, untrusted] }
    end

    def projected_expression?(expression, ctes, scopes, history:)
      history ? history_document?(expression, ctes, scopes) : untrusted_expression?(expression, ctes, scopes)
    end

    def expression_name(node)
      case node.node
      when :column_ref then node.column_ref.fields.last.string&.sval
      when :func_call then node.func_call.funcname.last.string.sval
      when :type_cast then expression_name(node.type_cast.arg)
      when :case_expr then "case"
      when :coalesce_expr then "coalesce"
      when :a_expr then "nullif" if node.a_expr.kind == :AEXPR_NULLIF
      else nil
      end
    end

    def untrusted_expression?(expression, ctes, scopes)
      case expression
      when PgQuery::ColumnRef
        qualifier, name = expression.fields.map { |field| field.string&.sval }.last(2).then { |names| names.size == 1 ? [nil, names.first] : names }
        scopes.each do |scope|
          columns = qualifier ? scope[:relations][qualifier] : scope[:columns]
          matches = columns&.select { |column, _| column == name }
          return matches.any?(&:last) if matches.present?
          return true if qualifier && columns
        end
        true
      when PgQuery::SubLink
        %i[EXPR_SUBLINK ARRAY_SUBLINK].include?(expression.sub_link_type) &&
          select_columns(expression.subselect.select_stmt, ctes, scopes).any?(&:last)
      when PgQuery::FuncCall
        !NON_CONTENT_FUNCTIONS.include?(builtin_name(expression.funcname)) &&
          (expression.args.any? { |argument| untrusted_expression?(argument, ctes, scopes) } ||
            (expression.agg_within_group && expression.agg_order.any? { |sort| untrusted_expression?(sort.sort_by.node, ctes, scopes) }))
      when PgQuery::CaseExpr
        untrusted_expression?(expression.defresult, ctes, scopes) ||
          expression.args.any? { |branch| untrusted_expression?(branch.case_when.result, ctes, scopes) }
      when PgQuery::BoolExpr, PgQuery::BooleanTest, PgQuery::NullTest
        false
      when PgQuery::A_Expr
        operator = builtin_name(expression.name)
        if expression.kind == :AEXPR_NULLIF
          untrusted_expression?(expression.lexpr, ctes, scopes)
        else
          expression.kind == :AEXPR_OP && !PREDICATE_OPERATORS.include?(operator) &&
            [expression.lexpr, expression.rexpr].any? { |argument| untrusted_expression?(argument, ctes, scopes) }
        end
      when Google::Protobuf::RepeatedField
        expression.any? { |value| untrusted_expression?(value, ctes, scopes) }
      else
        expression.class.respond_to?(:descriptor) && expression.class.descriptor.any? do |field|
          field.type == :message && untrusted_expression?(field.get(expression), ctes, scopes)
        end
      end
    end

    def validate_nodes!(parsed)
      tables = Set.new
      ctes = {}

      parsed.walk! do |_parent, _field, node, location|
        next if node.is_a?(Google::Protobuf::RepeatedField)

        case node
        when PgQuery::SelectStmt
          raise ArgumentError if node.into_clause || node.locking_clause.any?

          if node.with_clause
            ctes[location] = [node.with_clause.recursive, node.with_clause.ctes.map { |entry| entry.common_table_expr.ctename }]
          end
        when PgQuery::CommonTableExpr
          raise ArgumentError unless node.ctequery.select_stmt
        when PgQuery::SubLink
          raise ArgumentError unless node.subselect.select_stmt
        when PgQuery::RangeVar
          raise ArgumentError unless node.schemaname.in?(["", SqlBoundary::SCHEMA]) && node.catalogname.empty?

          alternative = METADATA_SOURCES.key(node.relname)
          raise InvalidQuery, "Use #{alternative} for permitted reporting metadata." if alternative

          next if node.schemaname.empty? && visible_cte?(node.relname, location, ctes)

          raise ArgumentError unless TABLES.key?(node.relname)

          tables << node.relname
        when PgQuery::FuncCall
          name = builtin_name(node.funcname)
          raise ArgumentError if blocked_function?(name, node.args.size)
        when PgQuery::TypeName
          raise ArgumentError if node.setof || node.pct_type || (blocked_builtin?(builtin_name(node.names)) && !curated_type?(node))
        when PgQuery::SQLValueFunction
          raise ArgumentError if BLOCKED_SQL_VALUES.include?(node.op)
        when PgQuery::ColumnRef
          raise ArgumentError if node.fields.size > 1 && blocked_field_call?(node.fields.last)
        when PgQuery::A_Indirection
          raise ArgumentError unless node.indirection.all?(&:a_indices)
        when PgQuery::A_Expr
          validate_operator!(node.name)
        when PgQuery::SortBy
          validate_operator!(node.use_op)
        when PgQuery::RangeTableSample
          raise ArgumentError unless builtin_name(node.method)
        else
          raise ArgumentError if node.class.name.end_with?("Stmt") && !node.is_a?(PgQuery::RawStmt)
        end
      end
      tables
    end

    def visible_cte?(name, location, ctes)
      ctes.any? do |scope, (recursive, names)|
        next false unless location.take(scope.size) == scope

        section, field, index = location.drop(scope.size)
        visible = !recursive && section == :with_clause && field == :ctes ? names.take(index) : names
        visible.include?(name)
      end
    end

    def validate_history_expression!(expression, ctes, scopes, range: false)
      case expression
      when PgQuery::SelectStmt
        select_columns(expression, ctes, scopes, history: true)
        return
      when PgQuery::A_Expr
        operator = builtin_name(expression.name)
        if history_document?(expression.lexpr, ctes, scopes)
          keys = history_operator_keys(operator, expression.rexpr)
          validate_projected_keys!(keys)
        elsif history_document?(expression.rexpr, ctes, scopes)
          validate_projected_keys!(operator == "<@" ? history_containment_keys(expression.lexpr) : nil)
        end
      when PgQuery::FuncCall
        if history_document?(expression.args.first, ctes, scopes)
          function = builtin_name(expression.funcname)
          argument = expression.args[1]
          keys = case function
                 when "jsonb_exists", "jsonb_extract_path", "jsonb_extract_path_text"
                   [sql_string(argument)]
                 when "jsonb_exists_any", "jsonb_exists_all"
                   history_array_keys(argument)
                 when "jsonb_path_exists", "jsonb_path_match", "jsonb_path_query", "jsonb_path_query_array", "jsonb_path_query_first"
                   history_jsonpath_keys(argument)
                 when "jsonb_object_keys"
                   [] unless range
                 when "jsonb_typeof", "jsonb_each", "count"
                   []
                 end
          validate_projected_keys!(keys)
        end
      when Google::Protobuf::RepeatedField
        expression.each { |entry| validate_history_expression!(entry, ctes, scopes, range:) }
        return
      end
      return unless expression.class.respond_to?(:descriptor)

      expression.class.descriptor.each do |field|
        validate_history_expression!(field.get(expression), ctes, scopes, range:) if field.type == :message
      end
    end

    def history_document?(expression, ctes, scopes)
      node = without_cast(expression)
      if node&.sub_link&.sub_link_type == :EXPR_SUBLINK
        return select_columns(node.sub_link.subselect.select_stmt, ctes, scopes, history: true).first&.last
      end
      if node&.coalesce_expr
        return node.coalesce_expr.args.any? { |arg| history_document?(arg, ctes, scopes) }
      end

      fields = node&.column_ref&.fields
      return false unless fields

      name = fields.last&.string&.sval
      qualifier = fields[-2]&.string&.sval if fields.size > 1
      scopes.each do |scope|
        columns = qualifier ? scope[:relations][qualifier] : scope[:columns]
        matches = columns&.select { |column, _| column == name }
        return matches.any?(&:last) if matches.present?
        return false if qualifier && columns
      end
      false
    end

    def history_operator_keys(operator, argument)
      case operator
      when *HISTORY_KEY_OPERATORS then [sql_string(argument)]
      when *HISTORY_PATH_OPERATORS then history_path_keys(argument)
      when *HISTORY_KEYS_OPERATORS then history_array_keys(argument)
      when "@>" then history_containment_keys(argument)
      when "@?", "@@" then history_jsonpath_keys(argument)
      end
    end

    def history_array_keys(argument)
      without_cast(argument)&.a_array_expr&.elements&.map { |entry| sql_string(entry) }
    end

    def history_path_keys(argument)
      path = history_array_keys(argument)
      unless path
        literal = sql_string(argument)
        path = PG::TextDecoder::Array.new.decode(literal) if literal&.start_with?("{")
      end
      path&.first(1)
    end

    def history_containment_keys(argument)
      json = JSON.parse(sql_string(argument).to_s)
      json.keys if json.is_a?(Hash)
    rescue JSON::ParserError
      nil
    end

    def history_jsonpath_keys(argument)
      key = sql_string(argument)&.match(/\A\$\.([a-z_]+)(?=\s|\[|\z)/)&.[](1)
      return unless key

      [key]
    end

    def validate_projected_keys!(keys)
      available = "Curated keys: #{HISTORY_FIELDS.keys.join(', ')}."
      if keys.nil? || keys.include?(nil)
        raise InvalidQuery, "Use literal curated keys when inspecting versions.object_changes. #{available}"
      end

      key = keys.find { |field| !HISTORY_FIELDS.key?(field) }
      raise InvalidQuery, "The versions.object_changes key #{key.inspect} is outside the curated projection. #{available}" if key
    end


    def sql_string(node)
      without_cast(node)&.a_const&.sval&.sval
    end

    def without_cast(node)
      node = node.type_cast.arg while node&.type_cast
      node
    end

    def builtin_name(nodes)
      names = nodes.map { |node| node.string&.sval }
      names.last if names.size == 1 || (names.size == 2 && names.first == "pg_catalog")
    end

    def blocked_builtin?(name)
      name.blank? || name.match?(BLOCKED_BUILTIN_FAMILIES) || BLOCKED_BUILTINS.include?(name)
    end

    def curated_type?(node)
      names = node.names.map { |name| name.string&.sval }
      names.size == 2 && names.first == SqlBoundary::SCHEMA && TABLES.key?(names.last)
    end

    def blocked_function?(name, argument_count)
      return false if %w[pg_typeof pg_column_size].include?(name) && argument_count == 1

      blocked_builtin?(name) || (name == "ts_rewrite" && argument_count != 3)
    end

    def blocked_field_call?(field)
      name = field.string&.sval
      name && blocked_builtin?(name) && TABLES.values.none? { |columns| columns.include?(name) }
    end

    def validate_operator!(nodes)
      return if nodes.empty? || builtin_name(nodes)

      raise ArgumentError
    end

    def blocked_column?(name)
      Redactor.credential_field?(name) || Redactor.sensitive_field?(name)
    end

    def execute(sql, row_limit:)
      pool = ActiveRecord::Base.connection_pool
      pool.with_connection do |connection|
        if connection.transaction_open?
          separate = pool.new_connection
          begin
            return execute_reporting_query(separate, sql, row_limit:)
          ensure
            separate.disconnect!
          end
        end

        execute_reporting_query(connection, sql, row_limit:)
      end
    end

    def execute_reporting_query(connection, sql, row_limit:)
      logger = ActiveRecord::Base.logger
      return execute_in_transaction(connection, sql, row_limit:) unless logger && Redactor.redact_arguments(sql) != sql

      logger.silence { execute_in_transaction(connection, sql, row_limit:) }
    end

    def view_definitions(connection)
      schema.to_h do |table, columns|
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
        predicate = " WHERE deleted_at IS NULL" if table == "events"
        [table, "SELECT #{projection} FROM public.#{source}#{predicate}"]
      end
    end

    def execute_in_transaction(connection, sql, row_limit:)
      connection.transaction do
        connection.execute("SET LOCAL TRANSACTION READ ONLY")
        connection.execute("SET LOCAL statement_timeout = '5000ms'")
        connection.execute("SET LOCAL search_path = pg_catalog, admin_mcp_sql, pg_temp")
        connection.execute("SET LOCAL ROLE admin_mcp_readonly")
        connection.exec_query(<<~SQL, "Admin MCP SQL")
          WITH admin_mcp_result AS MATERIALIZED (
            SELECT * FROM (#{sql}
            ) AS requested_rows LIMIT #{Integer(row_limit)}
          )
          SELECT admin_mcp_result.*
          FROM admin_mcp_result
          WHERE CAST(CASE
            WHEN (SELECT sum(octet_length(row_to_json(result_row)::text)) FROM admin_mcp_result AS result_row) > #{MAX_RESULT_BYTES}
              THEN '#{OVERSIZE_RESULT_MARKER}'
            ELSE '1'
          END AS integer) = 1
        SQL
      end
    end

    def safe_version_changes_projection
      <<~SQL.squish
        COALESCE((
          SELECT jsonb_object_agg(field, change)
          FROM (VALUES #{HISTORY_FIELDS.map { |field, type| "('#{field}', '#{type}')" }.join(', ')}) AS allowed(field, value_type)
          CROSS JOIN LATERAL (SELECT object_changes -> field AS change) AS version_change
          WHERE CASE WHEN jsonb_typeof(change) = 'array' THEN jsonb_array_length(change) = 2 ELSE false END
            AND jsonb_typeof(change -> 0) IN (value_type, 'null')
            AND jsonb_typeof(change -> 1) IN (value_type, 'null')
        ), '{}'::jsonb) AS object_changes
      SQL
    end

  end
end
