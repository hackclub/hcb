# frozen_string_literal: true

module AgentDb
  # Notices saves as they commit, so a row is redone seconds after its record
  # changes rather than at the next sweep. Like revalidating a page on demand.
  #
  # It only notices saves that run callbacks. update_all, update_columns and
  # raw SQL get past it: the sweep catches those that touch updated_at, and
  # the nightly rebuild catches the rest.
  #
  # This is the one place that sees a record as it's destroyed, and what a
  # record pointed at before a change. `refresh_when ... via:` dependencies
  # are read here, off the record, for that reason.
  module Watcher
    # Several saves of one record in a row become one refresh.
    DEBOUNCE = 5.seconds

    module_function

    def install!
      watched_models.each do |model|
        next if model.instance_variable_get(:@agent_db_watched)

        model.instance_variable_set(:@agent_db_watched, true)
        model.after_commit { AgentDb::Watcher.changed(self) }
      end
    end

    def watched_models
      AgentDb.tables.flat_map { |table| [table.source_model, *table.dependencies.map(&:model)] }.uniq
    end

    # Runs inside whatever request or job saved the record, so it does one
    # cache write and at most one enqueue, and never raises.
    def changed(record)
      model_name = record.class.base_class.name
      direct = direct_source_ids(model_name, record)
      # A record with a two-column key can't be looked up again by ID.
      ids = record.id.is_a?(Array) ? [] : [record.id]

      key = "agent_db/changed/#{model_name}/#{Array(record.id).join("-")}/#{Zlib.crc32(direct.to_json)}"
      return unless Rails.cache.write(key, true, unless_exist: true, expires_in: DEBOUNCE)

      AgentDb::RefreshJob.set(wait: DEBOUNCE).perform_later(model_name, ids, direct)
    rescue => e
      Rails.error.report(e, handled: true)
    end

    # { table name => source IDs } this record names through `via:`.
    def direct_source_ids(model_name, record)
      AgentDb.tables.each_with_object({}) do |table, found|
        ids = table.dependencies.select { |dependency| dependency.model_name == model_name }.flat_map { |dependency| dependency.source_ids_on(record) }
        found[table.table_name] = ids.uniq if ids.any?
      end
    end
  end
end
