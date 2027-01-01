# frozen_string_literal: true

module AgentDb
  # Renders rows from HCB's records and writes them to a table.
  #
  #   rebuild!       every row, then drops rows whose record is gone
  #   sweep!         rows whose record (or something it depends on) was saved
  #                  since the last sweep
  #   refresh(ids)   these records now
  #   reconcile!     rows that disagree with the tables they're derived from
  #
  # A row that points at another table's row (`references:`) and stops
  # pointing at it, or starts, changes that row too: a transaction that moves
  # from one organization to another changes both balances. So when a
  # reference changes, the rows on both ends are redone. The old end is read
  # from the row as it was stored, which is the only place that still knows.
  #
  # All three render through the table class, so a row is the same however
  # it got there.
  class Refresher
    BATCH_SIZE = 1_000
    # Sweeps look this far behind the last one, for transactions that were
    # open when it ran and committed after.
    SWEEP_OVERLAP = 2.minutes
    # The most rows one reconcile redoes. More than this disagreeing is a
    # bug to fix, not something to paper over every minute.
    RECONCILE_LIMIT = 500

    attr_reader :table

    def initialize(table)
      @table = table
    end

    def rebuild!
      exclusively do |db|
        started_at = Time.current
        # The agents database's own clock, since rows are stamped with it.
        cutoff = db.select_value("SELECT clock_timestamp()")
        count = 0

        # IDs first, then records: plucking through a relation with
        # `includes` would try to join what it preloads.
        table.source.unscope(:order, :includes, :preload, :eager_load).in_batches(of: BATCH_SIZE) do |batch|
          count += write(load(batch.pluck(table.source_model.primary_key)))
        end

        db.execute("DELETE FROM #{name} WHERE _refreshed_at < #{db.quote(cutoff)}")
        finish(fresh_as_of: started_at, reconciled_at: started_at, started_at:)
        count
      end
    end

    def sweep!
      state = Freshness.state(table)
      return rebuild! if state.nil? || state["needs_rebuild"] || state["fresh_as_of"].nil?

      exclusively do
        started_at = Time.current
        count = refresh(changed_source_ids(state["fresh_as_of"] - SWEEP_OVERLAP))

        finish(fresh_as_of: started_at, started_at:)
        count
      end
    end

    # Renders these source records now. A record that's gone, or no longer
    # in the table's source, loses its row. `cascade: false` leaves the rows
    # these ones point at alone.
    def refresh(ids, cascade: true)
      ids = Array(ids).compact.uniq
      count = 0
      moved = Hash.new { |hash, table_name| hash[table_name] = Set.new }

      ids.each_slice(BATCH_SIZE) do |slice|
        before = cascade ? references_of(slice) : {}
        records = load(slice)
        count += write(records)
        gone = slice - records.map(&:id)
        Connection.loader { |db| db.execute("DELETE FROM #{name} WHERE _source_id IN (#{gone.map(&:to_i).join(", ")})") } if gone.any?
        changed_references(before, references_of(slice)).each { |table_name, public_ids| moved[table_name].merge(public_ids) } if cascade
      end

      moved.each do |table_name, public_ids|
        other = self.class.new(AgentDb.table(table_name))
        other.refresh(other.source_ids_of(public_ids.to_a), cascade: false)
      end

      count
    end

    # Redoes rows the table's `reconcile` check says disagree with the tables
    # they're derived from, and records how many still disagree afterwards.
    # Returns how many it redid, or nil if it didn't run.
    def reconcile!
      rule = table.reconcile
      return nil if rule.nil?

      # Half-built tables disagree with everything. Wait for the ones the
      # check reads.
      read = AgentDb.tables.select { |other| other == table || rule[:sql].match?(/\b#{DATA_SCHEMA}\.#{other.table_name}\b/) }.map(&:table_name)
      return nil if Freshness.all.any? { |row| row["name"].in?(read) && (row["needs_rebuild"] || row["fresh_as_of"].nil?) }

      disagreeing = "SELECT q._source_id FROM (#{rule[:sql]}) q"
      ids = Connection.loader { |db| db.select_values("#{disagreeing} LIMIT #{RECONCILE_LIMIT}") }
      refresh(ids, cascade: false) if ids.any?

      left = ids.any? ? Connection.loader { |db| db.select_value("SELECT count(*) FROM (#{disagreeing}) c") } : 0
      Freshness.record(table, unreconciled_rows: left)
      Rails.error.report(Error.new("#{table.table_name}: #{left} rows still fail the check that #{rule[:what]}"), handled: true) if left.positive?
      ids.size
    end

    # Source IDs to redo because `model_name` records with these IDs changed.
    def source_ids_for(model_name, ids)
      found = []
      found.concat(ids) if table.source_model.base_class.name == model_name
      table.dependencies.select { |dependency| dependency.model_name == model_name }.each do |dependency|
        # A model with a two-column key is followed by `via:` alone, from
        # the record itself (see Watcher).
        next if dependency.model.primary_key.is_a?(Array)

        found.concat(dependency.source_ids(dependency.model.unscoped.where(dependency.model.primary_key => ids)))
      end
      found.compact.uniq
    end

    # The source IDs behind rows' public `id` values.
    def source_ids_of(public_ids)
      return [] if public_ids.empty?

      Connection.loader { |db| db.select_values("SELECT _source_id FROM #{name} WHERE id IN (#{public_ids.map { |id| db.quote(id.to_s) }.join(", ")})") }
    end

    private

    def name = "#{DATA_SCHEMA}.#{table.table_name}"

    # One rebuild or sweep of a table at a time. A second one that starts
    # while the first is running does nothing and returns nil.
    def exclusively
      Connection.loader do |db|
        key = db.quote("agent_db/#{table.table_name}")
        return nil unless db.select_value("SELECT pg_try_advisory_lock(hashtext(#{key}))")

        begin
          yield db
        rescue => e
          fail!(e)
          raise
        ensure
          db.execute("SELECT pg_advisory_unlock(hashtext(#{key}))")
        end
      end
    end

    def load(ids) = table.source.unscope(:order).where(table.source_model.primary_key => ids).to_a

    def changed_source_ids(since)
      source_model = table.source_model
      ids = source_model.unscoped.where(source_model.arel_table[:updated_at].gteq(since)).pluck(source_model.primary_key)

      table.dependencies.each do |dependency|
        changed = dependency.model.unscoped.where(dependency.model.arel_table[:updated_at].gteq(since))
        ids.concat(dependency.source_ids(changed))
      end

      ids.compact.uniq
    end

    # What each stored row points at in other tables, as
    # { source ID => { column name => public ID } }.
    def references_of(source_ids)
      columns = table.stored_columns.select(&:references)
      return {} if columns.empty? || source_ids.empty?

      Connection.loader do |db|
        names = columns.map { |column| db.quote_name(column.name) }.join(", ")
        db.select_all("SELECT _source_id, #{names} FROM #{name} WHERE _source_id IN (#{source_ids.map(&:to_i).join(", ")})")
      end.to_h { |row| [row["_source_id"], row.except("_source_id")] }
    end

    # The rows on either end of every reference that differs between two
    # readings, as { table name => public IDs }. A row that appeared or
    # went away counts as changing all of its references.
    def changed_references(before, after)
      table.stored_columns.select(&:references).each_with_object({}) do |column, found|
        (before.keys | after.keys).each do |source_id|
          was = before.dig(source_id, column.name)
          is = after.dig(source_id, column.name)
          (found[column.references] ||= []).push(was, is) unless was == is
        end
        found[column.references]&.compact!
      end.compact_blank
    end

    def write(records)
      return 0 if records.empty?

      rows = table.render(records)
      columns = rows.first.keys

      Connection.loader do |db|
        names = columns.map { |column| db.quote_name(column) }
        # An array of nothing but NULLs has no type of its own.
        literal = ->(column, value) { column == "_team_ids" ? "#{db.quote(value)}::bigint[]" : db.quote(value) }
        values = rows.map { |row| "(#{columns.map { |column| literal.call(column, row[column]) }.join(", ")}, now())" }
        updates = (names - ['"_source_id"']).map { |column| "#{column} = EXCLUDED.#{column}" }

        db.execute(<<~SQL)
          INSERT INTO #{name} (#{names.join(", ")}, _refreshed_at) VALUES #{values.join(", ")}
          ON CONFLICT (_source_id) DO UPDATE SET #{updates.join(", ")}, _refreshed_at = EXCLUDED._refreshed_at
        SQL
      end

      rows.size
    end

    def finish(started_at:, **marks)
      Freshness.record(table, last_refresh_seconds: (Time.current - started_at).round(2), row_count: Freshness.count_rows(table), last_error: nil, needs_rebuild: (false if marks.key?(:reconciled_at)), **marks)
    end

    def fail!(error)
      Freshness.record(table, last_error: "#{error.class}: #{error.message}".truncate(500), last_error_at: Time.current)
    rescue
      nil
    end

  end
end
