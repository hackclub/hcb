# frozen_string_literal: true

module AdminMcp
  # Runs an agent's SELECT against its own virtual tables.
  class Reader
    Result = Data.define(:columns, :rows, :tables, :truncated, :hidden, :user_written, :linked)

    TIMEOUT = "20s"
    DEFAULT_ROWS = 100
    MAX_ROWS = 1_000
    MAX_BYTES = 80_000 # what most clients will still pass to the model whole

    def initialize(access)
      @access = access
      @catalog = Catalog.new(access)
    end

    attr_reader :access, :catalog

    def query(sql, limit: DEFAULT_ROWS, offset: 0)
      statements = Sql.parse(sql)
      raise Error, "Send one query at a time." if statements.size != 1
      raise Error, "`query` only reads, so it takes a SELECT. To change something, use `submit`." unless statements.first.node == :select_stmt

      select(statements.first, limit: limit.clamp(1, MAX_ROWS), offset: [offset, 0].max)
    end

    # `fill` is which cells to fill in after the query: nil for all it may, or one kind.
    def select(statement, limit:, offset: 0, links: true, fill: nil)
      Sql.resolve_ids!(statement) { |model, id| knows_of?(model, id) }
      select = statement.select_stmt
      tables = Sql.check!(select, catalog)
      linked = links ? add_links!(select) : false

      columns, rows = run(tables, Sql.deparse(statement), limit: limit + 1, offset:)
      truncated = rows.size > limit
      rows = rows.first(limit)
      rows, cut = fit(rows)

      cells = Cells.new(catalog, self)
      rows = cells.fill(rows, only: fill)

      Result.new(columns:, rows:, tables:, truncated: truncated || cut, hidden: cells.hidden, user_written: user_written(select, tables, columns), linked:)
    end

    # Which of `ids` this agent can see in a table.
    def visible_ids(table, ids)
      return [] if ids.empty?

      run([table], "SELECT id FROM #{table} WHERE id IN (#{ids.map { |id| Integer(id) }.join(", ")})", limit: ids.size, offset: 0).last.flatten.map(&:to_i)
    end

    # Whether this agent may be told a record exists, having only its link or ID.
    def knows_of?(model, id)
      return true unless access.filtered?

      PublicId::TABLES.fetch(model, []).any? { |table| catalog.all.key?(table) && visible_ids(table, [id]).any? }
    end

    # A table's columns and their types, without reading any rows.
    def column_types(table)
      sql = compose([table], "SELECT * FROM #{table}", limit: 0, offset: 0)
      sandbox { |connection| connection.exec_query(sql).then { |result| result.columns.index_with { |name| result.column_types[name]&.type || :text } } }
    end

    def compose(tables, sql, limit:, offset:)
      # A plain CTE is merged into the query around it, and Postgres may then run
      # the agent's conditions before ours. A condition that fails on certain
      # values (1/(x-5), a bad cast) could then report on rows it can't see.
      # MATERIALIZED makes ours finish first. When a table shows every row there's
      # nothing to give away, and merging keeps big tables fast.
      ctes = catalog.with_requirements(tables).map do |table|
        fence = access.filtered? || table.narrowed?(access) ? "MATERIALIZED" : "NOT MATERIALIZED"
        "#{table.name} AS #{fence} (#{table.to_sql(access)})"
      end

      "#{"WITH #{ctes.join(", ")} " if ctes.any?}SELECT * FROM (#{sql}) AS agent_query LIMIT #{Integer(limit)} OFFSET #{Integer(offset)}"
    end

    private

    def run(tables, sql, limit:, offset:)
      composed = compose(tables, sql, limit:, offset:)

      sandbox do |connection|
        result = connection.exec_query(composed, "AdminMcp")
        [result.columns, result.cast_values.map { |row| result.columns.one? ? [plain(row)] : row.map { |value| plain(value) } }]
      end
    rescue ActiveRecord::QueryCanceled
      raise Error, "That took longer than #{TIMEOUT}. Filter to fewer rows or a shorter time, or ask a smaller question first."
    rescue ActiveRecord::StatementInvalid => e
      raise Error, explain(e, tables)
    end

    # Read only and short, and it can't see any real table by its bare name:
    # only the CTEs, which spell theirs out. A second lock behind Sql.check!.
    def sandbox
      result = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        connection = ActiveRecord::Base.connection
        connection.execute("SET LOCAL transaction_read_only = on; SET LOCAL search_path = pg_catalog; SET LOCAL statement_timeout = '#{TIMEOUT}'; SET LOCAL lock_timeout = '2s'; SET LOCAL jit = off")
        result = yield connection
        raise ActiveRecord::Rollback
      end
      result
    end

    def plain(value)
      case value
      when BigDecimal then value.frac.zero? ? value.to_i : value.round(6).to_f
      when Time, DateTime, ActiveSupport::TimeWithZone then value.iso8601
      when Date then value.iso8601
      when ActiveSupport::Duration then value.inspect
      when Float then value.finite? ? value : value.to_s
      when Array then value.map { |item| plain(item) }
      when Hash then value.transform_values { |item| plain(item) }
      when String then value.scrub
      when nil, true, false, Integer then value
      else value.to_s
      end
    end

    def fit(rows)
      size = 0
      kept = rows.take_while { |row| (size += row.to_json.bytesize) <= MAX_BYTES }
      kept = rows.first(1) if kept.empty? && rows.any?
      [kept, kept.size < rows.size]
    end

    # C5: rows that stand for records carry a link to each one, even if the agent
    # forgot to ask. Totals don't stand for one record, so they're left alone.
    def add_links!(select)
      return false if select.op != :SETOP_NONE || select.group_clause.any? || select.distinct_clause.any? || select.from_clause.empty?

      aggregate = false
      select.target_list.each do |target|
        Sql.walk(target) { |kind, node, _| aggregate = true if kind == :func_call && node.over.nil? && Sql.function_name(node).match?(/\A(count|sum|avg|min|max|\w+_agg|bool_\w+|every|mode|percentile_\w+|stddev\w*|var\w*|corr)\z/) }
      end
      return false if aggregate

      sources = select.from_clause.flat_map { |item| sources_in(item) }
      shown = select.target_list.map { |target| star_or_name(target.res_target) }

      sources.map(&:last).each do |name|
        next if shown.include?("*") || shown.include?("#{name}.*") || shown.include?("#{name}.url") || (sources.one? && shown.include?("url"))

        column = sources.one? ? "url" : "#{name}_url"
        select.target_list << PgQuery.parse(%(SELECT "#{name}".url AS "#{column}")).tree.stmts.first.stmt.select_stmt.target_list.first
      end
      sources.any? || shown.any? { |name| name.to_s.end_with?("url", "*") }
    end

    def sources_in(item)
      case item.node
      when :range_var
        table = catalog.all[item.range_var.relname]
        table&.linkable?(access) ? [[table, item.range_var.alias&.aliasname || item.range_var.relname]] : []
      when :join_expr then sources_in(item.join_expr.larg) + sources_in(item.join_expr.rarg)
      else []
      end
    end

    def star_or_name(target)
      return target.name if target.name.present? && target.val.node != :column_ref
      return unless target.val.node == :column_ref

      target.val.column_ref.fields.map { |field| field.node == :a_star ? "*" : field.string.sval }.join(".")
    end

    # Which result columns could hold text somebody typed. It follows names
    # through aliases and subqueries, and guesses yes when it can't tell.
    def user_written(select, tables, columns)
      names = tables.flat_map { |name| catalog.fetch(name).columns.select(&:user_written?).map(&:name) }.to_set

      3.times do
        Sql.walk(select) do |kind, node, _|
          next unless kind == :res_target && node.name.present? && node.val

          Sql.walk(node.val) { |inner, ref, _| names << node.name if inner == :column_ref && ref.fields.last.node == :string && names.include?(ref.fields.last.string.sval) }
        end
      end

      unnamed = select.target_list.any? { |target| target.res_target.name.blank? && target.res_target.val&.node != :column_ref }
      columns.select { |column| names.include?(column) || (unnamed && names.any? && column.match?(/\A(\?column\?|coalesce|concat|lower|upper|array_agg|string_agg|jsonb_agg|json_agg|case|max|min|array|row)\z/)) }
    end

    def explain(error, tables)
      message = error.cause&.message.to_s.lines.first.to_s.delete_prefix("ERROR:").strip
      column = message[/column "?([\w.]+)"? does not exist/, 1]
      return "HCB couldn't run that: #{message}" unless column

      name = column.split(".").last
      withheld = Catalog.tables.values.find { |table| table.withheld.include?(name) }
      return "#{name} is a credential, so agents never get it. No approval changes that." if withheld

      # Naming the real columns saves the agent a call to `describe`.
      known = tables.index_with { |table| catalog.fetch(table).columns_for(access).map(&:name) }
      close = DidYouMean::SpellChecker.new(dictionary: known.values.flatten.uniq).correct(name).first
      "There's no column #{column}.#{" Did you mean #{close}?" if close} #{known.first(4).map { |table, columns| "#{table} has: #{columns.join(", ")}." }.join(" ")}"
    end

  end
end
