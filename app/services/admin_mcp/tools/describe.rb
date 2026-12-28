# frozen_string_literal: true

module AdminMcp
  module Tools
    class Describe < Base
      tool_name "describe"
      title "See HCB's tables"
      description "Lists HCB's tables, or the columns, examples and possible writes of the tables you name. Name every table you'll need in one call."
      input_schema(
        properties: {
          tables: { type: "array", items: { type: "string" }, maxItems: 15, description: "Table names. Leave out to list them all." },
          goal: GOAL,
        },
        required: []
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false, title: "See HCB's tables")

      class << self
        private

        def perform(connection, log, tables: [])
          access = Access.new(connection)
          catalog = Catalog.new(access)
          log[:tables] = tables
          return list(catalog, access) if tables.blank?

          reader = Reader.new(access)
          { mode: access.mode, tables: tables.uniq.first(15).map { |name| name == "sensitive_access" ? { name:, writes: Actions.writes_to(name, connection) } : detail(catalog.fetch(name), reader, access) } }
        end

        def list(catalog, access)
          grouped = catalog.all.values.group_by(&:group)
          {
            mode: access.mode,
            note: ("This agent doesn't see everything: it's acting as #{access.mode}. Say so if it affects your answer." if access.filtered?),
            tables: grouped.transform_values { |tables| tables.to_h { |table| [table.name, table.about] } },
            writable: Actions.list.group_by(&:table).transform_values { |actions| actions.map(&:operation).uniq.map(&:upcase).join(", ") },
          }.compact
        end

        def detail(table, reader, access)
          types = reader.column_types(table.name)
          {
            name: table.name, about: table.about,
            columns: table.columns_for(access).to_h { |column| [column.name, [types[column.name], column.note, flag(column)].compact.join(". ")] },
            never_shown: table.withheld.presence&.then { |names| "#{names.join(", ")}: credentials, not shared even with approval" },
            examples: table.examples.presence,
            writes: Actions.writes_to(table.name, access.connection).presence,
          }.compact
        end

        def flag(column)
          case column.kind
          when :sensitive then "Hidden until your person approves sharing it. NULL means there's nothing to hide"
          when :user_written, :encrypted then "User-written"
          end
        end

      end

    end
  end
end
