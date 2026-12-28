# frozen_string_literal: true

module AdminMcp
  # Turns INSERT, UPDATE and DELETE into HCB actions. None of the agent's SQL is
  # ever run as a write: the rows it picks and the values it sets are read with a
  # SELECT over the agent's own tables, and each row becomes one exact action
  # with its ids and values written out. That's what a person approves (A4).
  class Writer
    MAX_ACTIONS = 100
    REPEAT_WINDOW = 24.hours

    # existing: this was asked before, so nothing new was made.
    Result = Data.define(:submission, :existing)

    def initialize(connection)
      @connection = connection
      @access = Access.new(connection)
      @reader = Reader.new(@access)
    end

    def submit(sql:, reason:, idempotency_key: nil, repeat: false)
      raise Error, "Say why in `reason`. Whoever approves this reads it, and it's kept." if reason.blank?
      raise Error, "Keep `reason` under 2,000 characters." if reason.length > 2_000

      if idempotency_key.present? && (earlier = @connection.submissions.find_by(idempotency_key:))
        raise Error, "You used the idempotency_key #{idempotency_key} for something different (request #{earlier.id}). Use a new one." if earlier.sql != sql

        return Result.new(submission: earlier, existing: true)
      end

      submission = build(sql, reason, idempotency_key.presence || SecureRandom.uuid)
      check!(submission)
      save(submission, repeat:)
    end

    # The request with every action worked out, but not checked or saved.
    def build(sql, reason, idempotency_key)
      submission = Submission.new(connection: @connection, sql:, reason: reason.strip, idempotency_key:, status: "waiting")
      @actions = []
      @labels = {}
      group = nil
      groups = 0

      Sql.parse(sql).each do |statement|
        case statement.node
        when :transaction_stmt
          case statement.transaction_stmt.kind
          when :TRANS_STMT_BEGIN, :TRANS_STMT_START then group = groups += 1
          when :TRANS_STMT_COMMIT then group = nil
          else raise Error, "Only BEGIN and COMMIT work. Leave out what you don't want."
          end
        when :insert_stmt then insert(submission, statement.insert_stmt, group)
        when :update_stmt then update(submission, statement.update_stmt, group)
        when :delete_stmt then delete(submission, statement.delete_stmt, group)
        when :select_stmt then raise Error, "`submit` is for changes. Use `query` to read."
        else raise Error, "HCB only takes INSERT, UPDATE and DELETE here, on the tables whose `describe` lists writes."
        end
        raise Error, "That's more than #{MAX_ACTIONS} actions. Nobody can review that many at once, so send fewer." if @actions.size > MAX_ACTIONS
      end

      raise Error, "There's nothing to do in that." if @actions.empty?

      submission.fingerprint = Digest::SHA256.hexdigest(@actions.map { |action| [action.kind, action.params.sort, action.atomic_group] }.to_json)
      submission
    end

    private

    def check!(submission)
      submission.actions.each do |action|
        handler = action.handler
        rule = @connection.rule_for(action.kind)
        raise Error, "#{@connection.user.name} has blocked this agent from this action (#{action.kind})." if rule == "blocked"

        handler.authorize!(@connection.effective_user)
        raise Error, "This agent is limited to chosen records, and this touches others." if handler.outside_limits?

        handler.check!
        raise Error, "#{action.kind} can't go between BEGIN and COMMIT: it reaches outside HCB, so it can't be rolled back." if action.atomic_group && !handler.atomic?

        action.needs_approval = rule == "approval" || (waits_on_earlier?(action) && handler.judged_by_earlier_steps?) || !handler.internal_and_reversible?
        action.state_at_request = handler.state
      rescue Error => e
        raise Error, submission.actions.size > 1 ? "Action #{action.position} (#{action.kind}): #{e.message} Nothing was sent." : e.message
      rescue Authz::NotAuthorized
        raise Error, "#{"Action #{action.position} (#{action.kind}): " if submission.actions.size > 1}HCB doesn't let #{@access.staff? ? "this person" : "a regular user"} do this. Nothing was sent."
      end
    end

    def waits_on_earlier?(action) = action.params.values.any? { |value| value.is_a?(Hash) && value.key?("ref") }

    def save(submission, repeat:)
      # Locked so two copies of a request sent at once don't both get in (A17).
      @connection.with_lock do
        raise Error, "This agent was disconnected." unless @connection.active?

        earlier = same_request(submission) unless repeat
        next Result.new(submission: earlier, existing: true) if earlier

        submission.save!
        Result.new(submission:, existing: false)
      end
    end

    # The same thing asked again, unless it was tried and something went wrong.
    def same_request(submission)
      return if submission.actions.all? { |action| action.kind.in?(%w[give_feedback cancel_request]) }

      @connection.submissions
                 .where(fingerprint: submission.fingerprint)
                 .where("status IN ('waiting', 'running') OR (status IN ('finished', 'rejected') AND created_at > ?)", REPEAT_WINDOW.ago)
                 .order(id: :desc)
                 .detect { |earlier| earlier.actions.none? { |action| action.failed? || action.undone_at? } }
    end

    def insert(submission, node, group)
      table = table_name(node.relation)
      raise Error, "ON CONFLICT isn't supported." if node.on_conflict_clause
      raise Error, "WITH isn't supported on a write. Put the query in the SELECT." if node.with_clause

      columns = node.cols.map { |col| col.res_target.name }
      raise Error, "Name the columns: INSERT INTO #{table} (...) VALUES (...)." if columns.empty? || node.select_stmt.nil?

      label = returning_label(node.returning_list)
      select = node.select_stmt.select_stmt

      rows = if select.values_lists.any?
               raise Error, "That's more than #{MAX_ACTIONS} actions." if select.values_lists.size > MAX_ACTIONS

               select.values_lists.flat_map { |values| read(values.list.items.to_a, columns) }
             else
               read(select.target_list.map { |target| target.res_target.val }, columns, from: select)
             end
      raise Error, "That INSERT ... SELECT matches no rows." if rows.empty?
      raise Error, "RETURNING id AS #{label} needs a single row." if label && rows.size > 1

      rows.each { |row| add(submission, "insert", table, row, set: columns, group:, label:) }
    end

    def update(submission, node, group)
      table = table_name(node.relation)
      raise Error, "WITH and RETURNING aren't supported on UPDATE." if node.with_clause || node.returning_list.any?

      set = node.target_list.map { |target| target.res_target.name }
      raise Error, "id can't be changed." if set.include?("id")

      values = node.target_list.map { |target| target.res_target.val }

      if (ref = ref_in_where(node.where_clause))
        rows = read(values, set).map { |row| row.merge("id" => { "ref" => ref }) }
      else
        id = column(node.relation, "id")
        rows = read([id, *values], ["id", *set], from: source(node.relation, node.from_clause, node.where_clause, table))
        raise Error, "Your UPDATE matches the same row more than once, with different values." if rows.uniq.size != rows.uniq { |row| row["id"] }.size

        rows.uniq!
        raise Error, "No #{table} you can see match that WHERE, so there's nothing to change." if rows.empty?
      end

      rows.each { |row| add(submission, "update", table, row, set:, group:) }
    end

    def delete(submission, node, group)
      table = table_name(node.relation)
      raise Error, "WITH and RETURNING aren't supported on DELETE." if node.with_clause || node.returning_list.any?

      action = Actions.for("delete", table).first || unsupported!("delete", table, [])
      rows = read(action.required.map { |name| column(node.relation, name) }, action.required, from: source(node.relation, node.using_clause, node.where_clause, table)).uniq
      raise Error, "No #{table} you can see match that WHERE, so there's nothing to delete." if rows.empty?

      rows.each { |row| add(submission, "delete", table, row, set: action.required, group:) }
    end

    def add(submission, operation, table, row, set:, group:, label: nil)
      kind = match(operation, table, row, set)
      missing = kind.required - row.keys
      raise Error, "INSERT INTO #{table} also needs #{missing.join(", ")}. For example: #{kind.example}" if missing.any?

      hidden = row.find { |_, value| value.is_a?(String) && value.match?(Cells::MARKER) }
      raise Error, "#{hidden.first} would hold a hidden or encrypted value (#{hidden.last[Cells::MARKER]}). Write out the value yourself instead of copying it." if hidden

      refs = row.values.filter_map { |value| value["ref"] if value.is_a?(Hash) && value.keys == ["ref"] }
      depends_on = refs.map { |ref| @labels[ref] || raise(Error, "ref('#{ref}') needs an earlier INSERT ... RETURNING id AS #{ref}.") }.uniq
      raise Error, "There are two rows called #{label}." if label && @labels.key?(label)

      action = submission.actions.build(kind: kind.kind, params: row, position: @actions.size + 1, label:, depends_on:, atomic_group: group, status: "waiting", needs_approval: true)
      @actions << action
      @labels[label] = action.position if label
    end

    def match(operation, table, row, set)
      candidates = Actions.for(operation, table)
      kind = candidates.find do |action|
        fits = (set - action.required - action.optional).empty?
        fits &&= action.sets.all? { |name, value| set.include?(name) && (value == :any || row[name] == value) } if action.sets
        fits
      end
      kind || unsupported!(operation, table, set)
    end

    def unsupported!(operation, table, set)
      never = Actions::NEVER[table]
      raise Error, never if never

      others = Actions.list.select { |action| action.table == table }
      if others.any?
        raise Error, "HCB can't do that #{operation.upcase}#{" (it sets #{set.join(", ")})" if set.any?}. On #{table} you can: #{others.map(&:example).join("; ")}. Change one thing per statement."
      end

      @reader.catalog.fetch(table) unless table == "sensitive_access"
      raise Error, "Agents can't change #{table} yet. Give your person the row's url so they can do it in HCB, and tell us it's needed: INSERT INTO feedback (needed) VALUES ('...')."
    end

    # Evaluates `values` into rows of plain values, one per row of `from`.
    # A ref() is set aside first, since its value doesn't exist yet.
    def read(values, columns, from: nil)
      raise Error, "There are #{columns.size} columns but #{values.size} values." if values.size != columns.size

      refs = {}
      targets = values.each_with_index.map do |value, index|
        if (ref = ref_name(value))
          refs[columns[index]] = { "ref" => ref }
          value = PgQuery::Node.new(a_const: PgQuery::A_Const.new(isnull: true))
        end
        PgQuery::Node.new(res_target: PgQuery::ResTarget.new(name: "v#{index}", val: value))
      end

      select = from ? from.dup : PgQuery::SelectStmt.new(limit_option: :LIMIT_OPTION_DEFAULT, op: :SETOP_NONE)
      raise Error, "UNION isn't supported in an INSERT." if select.op != :SETOP_NONE

      select.target_list.clear
      targets.each { |target| select.target_list << target }

      # Never fills in hidden or encrypted cells: that would copy them into a
      # request other people read.
      result = @reader.select(Sql.select_node(select), limit: MAX_ACTIONS, links: false, fill: "link")
      raise Error, "That matches more than #{MAX_ACTIONS} rows. Nobody can review that many at once, so send fewer." if result.truncated

      result.rows.map { |row| columns.zip(row).to_h.merge(refs) }
    end

    # The rows an UPDATE or DELETE would touch, as a SELECT.
    def source(relation, others, where, table)
      raise Error, "Say which rows with WHERE. HCB won't change every row in #{table}." if where.nil?

      PgQuery::SelectStmt.new(
        from_clause: [PgQuery::Node.new(range_var: relation), *others],
        where_clause: where, limit_option: :LIMIT_OPTION_DEFAULT, op: :SETOP_NONE
      )
    end

    def column(relation, name)
      fields = [relation.alias&.aliasname.presence || relation.relname, name].map { |part| PgQuery::Node.new(string: PgQuery::String.new(sval: part)) }
      PgQuery::Node.new(column_ref: PgQuery::ColumnRef.new(fields:))
    end

    def table_name(relation)
      raise Error, "Leave out the schema: write #{relation.relname}." if relation.schemaname.present?

      relation.relname
    end

    def returning_label(list)
      return if list.empty?

      target = list.first.res_target
      is_id = list.size == 1 && target.val.node == :column_ref && target.val.column_ref.fields.last.node == :string && target.val.column_ref.fields.last.string.sval == "id"
      raise Error, "RETURNING only takes `id AS some_name`, for later statements to use as ref('some_name')." unless is_id

      target.name.presence
    end

    def ref_name(value)
      return unless value&.node == :func_call && Sql.function_name(value.func_call) == "ref"

      argument = value.func_call.args.first
      argument&.node == :a_const && argument.a_const.sval&.sval.presence || raise(Error, "ref takes a name in quotes, like ref('new_org').")
    end

    # WHERE id = ref('new_org')
    def ref_in_where(where)
      return unless where&.node == :a_expr && where.a_expr.kind == :AEXPR_OP && where.a_expr.name.first.string.sval == "="

      column = where.a_expr.lexpr
      ref_name(where.a_expr.rexpr) if column.node == :column_ref && column.column_ref.fields.last.string&.sval == "id"
    end

  end
end
