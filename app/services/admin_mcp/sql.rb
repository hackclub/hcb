# frozen_string_literal: true

module AdminMcp
  # Parses an agent's SQL and refuses anything that isn't plainly a query over
  # the virtual tables. Every rule here is a list of what's allowed, so a Postgres
  # feature nobody thought about is refused rather than let through.
  module Sql
    NODES = %i[
      select_stmt res_target column_ref a_star a_const integer float boolean string bit_string list
      a_expr bool_expr null_test boolean_test case_expr case_when coalesce_expr min_max_expr a_array_expr
      func_call type_cast type_name sort_by window_def sub_link range_var range_subselect join_expr
      with_clause common_table_expr alias grouping_set grouping_func a_indirection a_indices sqlvalue_function
      collate_clause range_function row_expr named_arg_expr
    ].to_set.freeze

    # Pure functions only: nothing that reads files, settings, other sessions or
    # tables by name, runs SQL held in a string, waits, or builds huge values.
    FUNCTIONS = %w[
      count sum avg min max array_agg string_agg jsonb_agg json_agg jsonb_object_agg bool_and bool_or every
      percentile_cont percentile_disc mode stddev stddev_pop stddev_samp variance var_pop var_samp corr
      row_number rank dense_rank percent_rank cume_dist ntile lag lead first_value last_value nth_value
      abs ceil ceiling floor round trunc mod power sqrt sign greatest least width_bucket ln log exp random
      lower upper initcap length char_length character_length substr substring position strpos left right
      btrim ltrim rtrim trim replace reverse concat concat_ws split_part starts_with md5 format
      regexp_replace regexp_match regexp_matches regexp_split_to_array regexp_split_to_table translate
      string_to_array array_to_string unnest cardinality array_length array_position array_remove array_append array_cat
      to_char to_date to_timestamp to_number date_trunc date_part extract age now make_date make_interval
      justify_days justify_hours justify_interval timezone isfinite date_bin
      generate_series overlaps
      jsonb_array_length jsonb_array_elements jsonb_array_elements_text jsonb_object_keys jsonb_each jsonb_each_text
      jsonb_extract_path jsonb_extract_path_text jsonb_build_object jsonb_build_array jsonb_typeof to_jsonb
      nullif coalesce num_nulls num_nonnulls like_escape similar_to_escape
    ].to_set.freeze

    TYPES = %w[
      int2 int4 int8 integer bigint smallint numeric decimal float4 float8 real bool boolean text varchar bpchar char
      date time timetz timestamp timestamptz interval json jsonb unknown
    ].to_set.freeze

    module_function

    def parse(sql)
      raise Error, "Write some SQL." if sql.blank?
      raise Error, "That's too long. Keep it under 20,000 characters." if sql.length > 20_000

      PgQuery.parse(sql).tree.stmts.map { |raw| raw.stmt }
    rescue PgQuery::ParseError => e
      raise Error, "HCB couldn't read that SQL: #{e.message.sub(/ \(scan\.l.*\)\z| \(gram\.y.*\)\z/, "")}"
    end

    # Yields every node under `message`, itself included, with its kind.
    def walk(message, &block)
      case message
      when PgQuery::Node
        inner = message.node && message.public_send(message.node)
        return if inner.nil?

        yield(message.node, inner, message)
        walk_fields(inner, &block)
      when Google::Protobuf::RepeatedField
        message.each { |item| walk(item, &block) }
      when Google::Protobuf::MessageExts
        kind = message.class.descriptor.name.split(".").last.underscore.to_sym
        yield(kind, message, nil)
        walk_fields(message, &block)
      end
    end

    def walk_fields(message, &block)
      message.class.descriptor.each do |field|
        value = field.get(message)
        walk(value, &block) if value.is_a?(Google::Protobuf::MessageExts) || value.is_a?(Google::Protobuf::RepeatedField)
      end
    end

    # Checks a SELECT and returns the virtual tables it reads.
    def check!(select, catalog)
      tables = []
      own_names = []

      walk(select) do |kind, node, _|
        case kind
        when :common_table_expr then own_names << node.ctename
        end
      end

      own_names.each do |name|
        raise Error, "Rename the CTE #{name}: it's already the name of a table." if catalog.known?(name)
        raise Error, "CTE names can't start with pg_." if name.start_with?("pg_")
      end

      walk(select) do |kind, node, _|
        raise Error, "HCB doesn't support #{kind.to_s.humanize.downcase} here. Only SELECT queries over the tables in `describe` work." unless NODES.include?(kind)

        case kind
        when :select_stmt then check_select!(node)
        when :range_var
          raise Error, "Leave out the schema: write #{node.relname}, not #{node.schemaname}.#{node.relname}." if node.schemaname.present? || node.catalogname.present?

          tables << catalog.fetch(node.relname).name unless own_names.include?(node.relname)
        when :func_call then check_function!(node)
        when :type_name then check_type!(node)
        when :sqlvalue_function
          raise Error, "Only current_date and current_timestamp work." unless node.op.in?(%i[SVFOP_CURRENT_DATE SVFOP_CURRENT_TIMESTAMP SVFOP_LOCALTIMESTAMP])
        end
      end

      tables.uniq
    end

    def check_select!(node)
      raise Error, "SELECT INTO isn't allowed." if node.into_clause
      raise Error, "Row locks (FOR UPDATE) aren't allowed." if node.locking_clause.any?
    end

    def function_name(node)
      parts = node.funcname.map { |part| part.string.sval }
      parts.shift if parts.size > 1 && parts.first == "pg_catalog"
      parts.join(".")
    end

    def check_function!(node)
      name = function_name(node)
      return if FUNCTIONS.include?(name)

      hint = name.in?(%w[ref hcb_id]) ? "#{name} takes one piece of text in quotes, and ref only works in `submit`." : "Work it out another way, or tell us it's needed (INSERT INTO feedback)."
      raise Error, "The function #{name}() isn't available. #{hint}"
    end

    def check_type!(node)
      name = node.names.map { |part| part.string.sval }.last.to_s
      raise Error, "Casting to #{name} isn't available." if name.present? && TYPES.exclude?(name)
    end

    # hcb_id('lit_abc') and hcb_id('https://hcb.hackclub.com/transactions/abc')
    # become the numeric id, since people paste links and public ids.
    # The block says whether the agent may learn that a record exists (see PublicId).
    def resolve_ids!(tree, &known)
      walk(tree) do |kind, node, wrapper|
        next unless kind == :func_call && wrapper && function_name(node) == "hcb_id"

        text = node.args.first&.then { |arg| arg.a_const&.sval&.sval if arg.node == :a_const }
        raise Error, "hcb_id takes one ID or link in quotes, like hcb_id('org_abc123')." if text.blank? || node.args.size != 1

        wrapper.a_const = PgQuery::A_Const.new(ival: PgQuery::Integer.new(ival: PublicId.resolve(text, &known)))
      end
      tree
    end

    # ival is 32 bits, which record ids fit in for now.
    def deparse(statement)
      PgQuery.deparse(PgQuery::ParseResult.new(version: PgQuery::PG_VERSION_NUM, stmts: [PgQuery::RawStmt.new(stmt: statement)]))
    end

    def select_node(select) = PgQuery::Node.new(select_stmt: select)

  end
end
