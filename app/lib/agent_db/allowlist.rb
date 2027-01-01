# frozen_string_literal: true

module AgentDb
  # What an agent's SQL may name: the tables its tier can see and the
  # functions below. Everything else is refused, in two places that share
  # this list:
  #
  #   here             `check!` reads the query with Postgres's own parser
  #                    before it runs, and refuses what isn't listed
  #   AgentDb::Schema  the tiers' login roles are granted these functions,
  #                    the ones behind operators and casts, and no others,
  #                    and can read none of Postgres's catalog
  #
  # Either is enough to keep a query to the tables. There are two so that a
  # mistake in one doesn't open anything.
  #
  # A harmless function that's missing is refused until someone adds it. The
  # refusal names it and is kept in meta.query_log, so the list can grow from
  # what agents actually ask for.
  module Allowlist
    FUNCTIONS = %w[
      count sum avg min max array_agg string_agg bool_and bool_or every
      stddev stddev_pop stddev_samp variance var_pop var_samp
      percentile_cont percentile_disc mode

      row_number rank dense_rank percent_rank cume_dist ntile lag lead first_value last_value nth_value

      abs round ceil ceiling floor trunc mod power sqrt sign div

      lower upper initcap length char_length character_length substring substr left right
      btrim ltrim rtrim lpad rpad repeat reverse replace translate overlay position strpos starts_with
      split_part concat concat_ws format to_char normalize
      regexp_replace regexp_match regexp_matches like_escape similar_to_escape

      now date_trunc date_part extract age timezone date_bin
      to_timestamp to_date make_date make_interval make_timestamptz generate_series

      unnest array_length cardinality array_position array_remove array_append array_cat
      array_to_string string_to_array
    ].freeze

    # Keywords that read the clock. The others of their kind (CURRENT_USER,
    # CURRENT_SCHEMA and so on) say how the database is set up.
    CLOCK_KEYWORDS = %i[
      SVFOP_CURRENT_DATE SVFOP_CURRENT_TIME SVFOP_CURRENT_TIME_N SVFOP_CURRENT_TIMESTAMP SVFOP_CURRENT_TIMESTAMP_N
      SVFOP_LOCALTIME SVFOP_LOCALTIME_N SVFOP_LOCALTIMESTAMP SVFOP_LOCALTIMESTAMP_N
    ].freeze

    # Views every tier has besides its tables.
    EXTRA_RELATIONS = %w[table_freshness].freeze

    WRITES = [PgQuery::InsertStmt, PgQuery::UpdateStmt, PgQuery::DeleteStmt, PgQuery::MergeStmt].freeze

    module_function

    # Raises Query::Rejected, naming what was refused, unless `sql` is one
    # SELECT over this tier's tables that calls only listed functions.
    def check!(sql, tier:)
      statements = parse(sql)
      raise Query::Rejected, "Send one SELECT statement." unless statements.size == 1 && statements.first.stmt.node == :select_stmt

      nodes = []
      each_node(statements.first.stmt) { |node| nodes << node }

      # A name a WITH query gives itself can be read like a table. One that
      # starts with pg_ would make Postgres's own table of that name look
      # like it was one of these wherever else the query names it.
      named = nodes.grep(PgQuery::CommonTableExpr).map(&:ctename)
      named.each { |name| refuse! "A WITH query can't be called #{name}: names that start with pg_ are Postgres's own." if name.downcase.start_with?("pg_") }

      relations = AgentDb.tables.select { |table| table.visible_to_tier?(tier) }.map(&:table_name) + EXTRA_RELATIONS + named
      nodes.each { |node| check_node!(node, relations) }

      true
    end

    # What to tell an agent about a table it named that isn't there.
    def table_hint(name)
      if Query::RENAMED.key?(name) then "HCB's code calls it #{name}; here it's #{Query::RENAMED[name]}."
      elsif AgentDb.tables.any? { |table| table.table_name == name } then "#{name} exists, but not for your access level."
      else "Use describe_data to list the tables."
      end
    end

    def parse(sql)
      PgQuery.parse(sql).tree.stmts
    rescue PgQuery::ParseError => e
      raise Query::Rejected, "#{e.message.sub(/\s*\(scan\.l:\d+\)\z/, "")}. Send one SELECT statement."
    end

    def check_node!(node, relations)
      case node
      when PgQuery::RangeVar
        refuse! "Name tables on their own, without a schema: #{[node.catalogname, node.schemaname, node.relname].compact_blank.join(".")} isn't allowed. #{table_hint(node.relname)}" if node.schemaname.present? || node.catalogname.present?
        refuse! "#{node.relname} isn't a table you can query. #{table_hint(node.relname)}" unless relations.include?(node.relname)
      when PgQuery::FuncCall
        name = names(node.funcname)
        name.shift if name.size > 1 && name.first == "pg_catalog"
        refuse! "#{name.join(".")}() isn't a function agents can call. describe_data lists the ones that are." unless name.size == 1 && FUNCTIONS.include?(name.first)
      when PgQuery::TypeName
        type = names(node.names).last.to_s
        refuse! "Values can't be cast to #{type}." if type.downcase.start_with?("reg")
      when PgQuery::SQLValueFunction
        refuse! "#{node.op.to_s.delete_prefix("SVFOP_")} isn't available to agents." unless CLOCK_KEYWORDS.include?(node.op)
      when PgQuery::IntoClause then refuse! "SELECT INTO isn't allowed. Queries are read-only."
      when PgQuery::LockingClause then refuse! "FOR UPDATE and FOR SHARE aren't allowed. Queries are read-only."
      when PgQuery::RangeTableSample then refuse! "TABLESAMPLE isn't allowed."
      when PgQuery::ParamRef then refuse! "Write values into the query itself: $#{node.number} has nothing to stand for."
      when *WRITES then refuse! "Only SELECT is allowed, inside WITH too. Queries are read-only."
      end
    end

    def names(list) = list.map { |name| name.string.sval }

    def refuse!(message) = raise(Query::Rejected, message)

    # Every node of a parsed statement, however deep: subqueries, WITH,
    # LATERAL, ORDER BY, LIMIT, window and filter clauses, all of it. It
    # walks every field of every node rather than a list of known places, so
    # a clause nobody thought of is still read.
    def each_node(value, &block)
      case value
      when Google::Protobuf::RepeatedField
        value.each { |element| each_node(element, &block) }
      when PgQuery::Node
        each_node(value[value.node.to_s], &block) if value.node
      when Google::Protobuf::MessageExts
        yield value
        value.class.descriptor.each do |field|
          child = value[field.name]
          each_node(child, &block) if child.is_a?(Google::Protobuf::MessageExts) || child.is_a?(Google::Protobuf::RepeatedField)
        end
      end
    end
  end
end
