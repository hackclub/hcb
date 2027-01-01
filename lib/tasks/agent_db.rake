# frozen_string_literal: true

namespace :agent_db do
  desc "Make the agents database match app/agent_tables (safe to run on every deploy)"
  task sync: :environment do
    AgentDb::Schema.sync! # checks its own work: see Schema.verify!
    puts "Synced #{AgentDb.tables.map(&:table_name).to_sentence}."
  end

  desc "Make the tiers' login roles and take Postgres's dangerous functions away from them. Once per server, as a superuser: AGENT_DATABASE_URL=postgres://<superuser>@... bin/rails agent_db:lock_down"
  task lock_down: :environment do
    AgentDb::Schema.lock_down!
    puts "Locked down. Now run agent_db:sync as the loader."
  end

  desc "Rebuild every table from scratch, or TABLE=name for one"
  task rebuild: :environment do
    tables = ENV["TABLE"] ? [AgentDb.table(ENV["TABLE"])] : AgentDb.tables
    tables.each do |table|
      started = Time.current
      count = AgentDb::Refresher.new(table).rebuild!
      puts "#{table.table_name}: #{count} rows in #{(Time.current - started).round(1)}s"
    end
  end

  desc "Pick up what changed since the last sweep"
  task sweep: :environment do
    AgentDb.tables.each do |table|
      started = Time.current
      count = AgentDb::Refresher.new(table).sweep!
      puts "#{table.table_name}: #{count} rows in #{(Time.current - started).round(1)}s"
    end
    AgentDb.tables.each do |table| # rubocop:disable Style/CombinableLoops -- every sweep first
      redone = AgentDb::Refresher.new(table).reconcile!
      puts "#{table.table_name}: redid #{redone} rows that disagreed" if redone
    end
  end

  desc "How current each table is"
  task status: :environment do
    AgentDb::Freshness.all.each do |row| # rubocop:disable Rails/FindEach -- an array
      puts row.slice("name", "row_count", "fresh_as_of", "reconciled_at", "needs_rebuild", "unreconciled_rows", "last_refresh_seconds", "last_error").to_json
    end
  end
end
