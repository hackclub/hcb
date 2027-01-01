# frozen_string_literal: true

module AgentDb
  # A table in the agents database, written like a view template: which
  # records it's made from, and what each row says about one of them.
  #
  # Subclass ApplicationTable in app/agent_tables. One source record makes one
  # row. Nothing is shown to anyone that the class doesn't spell out: a column
  # is for staff unless it says `team:`, and a table has no rows for members
  # unless it says `team_rows` or `own_rows`.
  class Table
    # Bump to regenerate every table after a change to how rows are stored.
    FORMAT = 2

    # Another model whose saves change this table's rows.
    Dependency = Struct.new(:model_name, :via, :resolver) do
      def model = model_name.constantize

      # Source IDs to redo for a relation of changed records.
      def source_ids(relation) = Array(via ? relation.pluck(via) : resolver.call(relation))

      # The same, read off one record in memory: what it points at now and
      # what it pointed at before this save. Works for a record that was
      # just destroyed. Only `via:` dependencies can answer.
      def source_ids_on(record)
        return [] unless via

        [record[via], *record.previous_changes[via.to_s]].compact.uniq
      end
    end

    # An organization whose members see the row. `position` is its place in
    # the row's stored _team_ids.
    Team = Struct.new(:name, :min_level, :resolver, :position)

    class << self
      def inherited(subclass)
        super
        subclass.instance_variable_set(:@columns, {})
        subclass.instance_variable_set(:@dependencies, [])
        subclass.instance_variable_set(:@teams, [])
        subclass.instance_variable_set(:@ignored_models, {})
      end

      # What `team_rows`, `refresh_when` and `refresh_ignores` have declared.
      attr_reader :teams, :dependencies, :ignored_models

      def table_name = name.delete_suffix("Table").underscore

      def description(text = nil)
        @description = text.squish if text
        @description
      end

      # The records rows are made from, with whatever the columns read
      # preloaded. One query per batch, never one per row.
      def source(&block)
        # Declaring it mustn't run it: building the relation reads HCB's
        # database, and a class has to load without one.
        return @source = block if block

        @source&.call
      end

      def source_model = source.klass

      # How old a row may be before answers that use it carry a warning.
      # Rows are normally seconds to a couple of minutes old.
      def stale_after(duration = nil)
        @stale_after = duration if duration
        @stale_after || 10.minutes
      end

      # The row's `id`: HCB's public ID for the record (org_..., lit_...).
      def id(description = nil, &value)
        column(:id, :text, description || "HCB's ID for this record.", team: :reader, &value || proc { |record| record.public_id })
      end

      # The record's page in HCB, so a person can check what an agent says.
      def url(&value)
        column(:url, :text, "This record's page in HCB.", team: :reader, &value)
      end

      def column(name, type, description, **, &)
        column = Column.new(name, type, description, **, &)
        raise ArgumentError, "#{table_name}.#{column.name} is declared twice" if @columns.key?(column.name)

        @columns[column.name] = column
      end

      # A column that exists in HCB but is never copied here. Declaring it
      # tells agents it's withheld rather than missing.
      def sensitive(name, description, policy: nil)
        column(name, :text, description, policy:, sensitive: true) { nil }
      end

      def columns = @columns.values
      def stored_columns = columns.select(&:stored?)
      def sensitive_columns = columns.select(&:sensitive?)
      def columns_for(tier) = columns.select { |column| column.visible_to_tier?(tier) }

      # Members of the organization the block names see the row. `min_role`
      # is the lowest role that does. Roles are inherited from parent
      # organizations, as Authz::Membership has them.
      #
      # A row that belongs to more than one organization says so once per
      # organization, each with a name:
      #
      #   team_rows(:reader, as: :sender)   { |transfer| transfer.source_event_id }
      #   team_rows(:reader, as: :receiver) { |transfer| transfer.event_id }
      #
      # Someone in either sees the row. A column is masked by the highest
      # role they hold in any of them, unless it says `of: :sender`, which
      # counts their role in that one only.
      def team_rows(min_role = :reader, as: :team, &organization_id)
        raise ArgumentError, "#{name}: team_rows #{as.inspect} is declared twice" if @teams.any? { |team| team.name == as.to_sym }

        @teams << Team.new(as.to_sym, ORG_ROLES.fetch(min_role), organization_id, @teams.size + 1)
      end

      # The user the block names sees the row whether or not they're in the
      # organization (a cardholder's own charges, a grantee's own grant), with
      # the columns a member holding `as` would see.
      def own_rows(as: :reader, &user_id)
        @own_rows = { level: ORG_ROLES.fetch(as), resolver: user_id }
      end

      def team(name) = teams.find { |team| team.name == name.to_sym }
      def own_rows_rule = @own_rows
      def member_visible? = teams.any? || own_rows_rule.present?

      def visible_to_tier?(tier) = tier != :member || member_visible?

      # Rows also change when other records do: a transaction's tags when a
      # tag is put on it. Every model a table reads has to be named here or
      # in `refresh_ignores`; spec/agent_db/tables_spec.rb fails otherwise.
      #
      # When the other record holds the source record's ID, name the column:
      #
      #   refresh_when "Ledger::Item::Tag", via: :ledger_item_id
      #
      # That also catches the record being destroyed, and the row it pointed
      # at before a change. Otherwise give a block, which gets a relation of
      # the changed records and returns the source IDs to redo. A block only
      # sees records as they are now, so it can't find what a destroyed or
      # moved record used to point at.
      def refresh_when(model_name, via: nil, &resolver)
        raise ArgumentError, "#{name}: refresh_when #{model_name} takes via: or a block, not both" unless via.nil? ^ resolver.nil?

        @dependencies << Dependency.new(model_name.to_s, via&.to_sym, resolver)
      end

      # A model the table reads whose changes it doesn't follow, and why
      # that's all right. Its changes reach the table at the nightly rebuild.
      def refresh_ignores(model_name, reason)
        raise ArgumentError, "#{name}: say why #{model_name} is ignored" if reason.blank?

        @ignored_models[model_name.to_s] = reason
      end

      # Every model whose changes the table has an answer for.
      def accounted_models
        [source_model.name, *dependencies.map(&:model_name), *ignored_models.keys].map { |model| model.safe_constantize&.base_class&.name || model }.uniq
      end

      # The models `source` preloads, read off its associations.
      def preloaded_models
        relation = source
        walk = lambda do |model, names|
          Array.wrap(names).flat_map do |entry|
            pairs = entry.is_a?(Hash) ? entry.to_a : [[entry, nil]]
            pairs.flat_map do |association, nested|
              reflection = model.reflect_on_association(association)
              next [] if reflection.nil? || reflection.polymorphic?

              found = reflection.chain.reject(&:polymorphic?).map(&:klass)
              found + walk.call(reflection.klass, nested)
            end
          end
        end

        walk.call(relation.klass, relation.includes_values + relation.preload_values + relation.eager_load_values).map { |model| model.base_class.name }.uniq
      end

      # A check that a table agrees with the tables it's derived from, run
      # after every sweep. The SQL reads the agents database and returns the
      # _source_id of each row that disagrees; those rows are redone.
      def reconcile(what = nil, sql = nil)
        @reconcile = { what: what.squish, sql: sql.squish } if sql
        @reconcile
      end

      # Work shared by a batch of rows: the block gets the batch's records
      # and what it returns is handed to every column block as a second
      # argument.
      def batch(&block)
        @batch = block if block
        @batch
      end

      # A row for each record, as { column name => value }.
      def render(records)
        context = batch&.call(records)

        records.map do |record|
          row = stored_columns.to_h { |column| [column.name, cast(column, column.value.call(record, context))] }
          row["_source_id"] = record.id
          row["_team_ids"] = teams.map { |team| team.resolver.call(record, context) } if teams.any?
          row["_owner_user_id"] = own_rows_rule[:resolver].call(record, context) if own_rows_rule
          row
        end
      end

      # Changes whenever the class's file does, so a deploy that changes how
      # a table is rendered regenerates it.
      def digest
        file = Object.const_source_location(name)&.first
        Digest::SHA256.hexdigest([FORMAT, file && File.read(file)].join("\n"))
      end

      def validate!
        raise ArgumentError, "#{name} needs a description" if description.blank?
        raise ArgumentError, "#{name} needs a source" if @source.nil?
        raise ArgumentError, "#{name} needs `id` and `url`" unless @columns.key?("id") && @columns.key?("url")

        reserved = columns.map(&:name) & %w[redacted row_refreshed_at]
        raise ArgumentError, "#{name}: #{reserved.to_sentence} is added to every table" if reserved.any?

        columns.each do |column|
          raise ArgumentError, "#{name}.#{column.name} says of: #{column.of.inspect} but no team_rows has that name" if column.of && team(column.of).nil?
          next unless column.team && !member_visible?

          raise ArgumentError, "#{name}.#{column.name} says team: but the table has no team_rows or own_rows" unless column.name.in?(%w[id url])
        end
      end

      private

      def cast(column, value)
        case column.type
        when :timestamp then value&.to_time&.utc
        when :text then value&.to_s
        when :text_array then value && Array(value).map(&:to_s)
        else value
        end
      end

    end

  end
end
