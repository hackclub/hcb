# frozen_string_literal: true

require_relative "authorization_matrix"

# Specs tagged :agent_db get a real second database next to the test one
# (created on first use), synced to the tables the spec names and emptied
# before each example.
#
#   RSpec.describe "something", :agent_db do
#     agent_tables SpecOrganizationsTable     # default: the real ones
#   end
module AgentDbSpecSupport
  # A table over organizations that uses every kind of rule, so the
  # infrastructure's specs don't depend on what the real tables declare.
  class ::SpecOrganizationsTable < ApplicationTable
    description "Organizations, for specs."
    source { Event.includes(:organizer_positions) }

    team_rows(:reader) { |event| event.id }
    own_rows(as: :member) { |event| event.point_of_contact_id }
    refresh_when "OrganizerPosition", via: :event_id

    id
    url { |event| "https://hcb.test/#{event.slug}" }
    column :name, :text, "Readers and up.", team: :reader
    column(:member_count, :integer, "Readers and up, and depends on another model.", team: :reader) { |event| event.organizer_positions.size }
    column(:for_members, :text, "Members and up.", team: :member) { |event| "members:#{event.id}" }
    column(:for_managers, :text, "Managers and admins, not auditors.", staff: :admin, team: :manager) { |event| "managers:#{event.id}" }
    column(:for_staff, :text, "Auditors and admins.") { |event| "staff:#{event.id}" }
    column(:for_admins, :text, "Admins only.", staff: :admin) { |event| "admins:#{event.id}" }
    sensitive :address, "Never stored."

  end

  # A row that belongs to two organizations, which ask for different roles.
  class ::SpecTransfersTable < ApplicationTable
    description "Transfers between two organizations, for specs."
    source { Disbursement.includes(:event) }

    team_rows(:member, as: :sender) { |transfer| transfer.source_event_id }
    team_rows(:reader, as: :receiver) { |transfer| transfer.event_id }
    own_rows(as: :manager) { |transfer| transfer.requested_by_id }
    refresh_when("Event") { |events| Disbursement.where(event_id: events.select(:id)).pluck(:id) }

    id { |transfer| "spt_#{transfer.id}" }
    url { |transfer| "https://hcb.test/transfers/#{transfer.id}" }
    column(:amount_cents, :bigint, "Anyone who sees the row.", team: :reader) { |transfer| transfer.amount }
    column(:receiver_id, :text, "Points at another table.", team: :reader, references: :spec_totals) { |transfer| transfer.event.public_id }
    column(:receiver_name, :text, "Depends on another model.", team: :reader) { |transfer| transfer.event.name }
    column(:for_managers, :text, "A manager of either side.", team: :manager) { |transfer| "managers:#{transfer.id}" }
    column(:sender_note, :text, "The sender's managers only.", team: :manager, of: :sender) { |transfer| "sender:#{transfer.id}" }
    column(:receiver_note, :text, "The receiver's members and up only.", team: :member, of: :receiver) { |transfer| "receiver:#{transfer.id}" }

  end

  # A table with a figure derived from another table's rows.
  class ::SpecTotalsTable < ApplicationTable
    description "What each organization has been sent, for specs."
    source { Event.all }

    team_rows(:reader) { |event| event.id }
    refresh_ignores "Disbursement", "Followed through spec_transfers pointing here."

    id
    url { |event| "https://hcb.test/#{event.slug}" }
    column(:received_cents, :bigint, "The sum of its transfers in.", team: :reader) { |event| Disbursement.where(event_id: event.id).sum(:amount) }

    reconcile "received_cents equals the sum of its transfers", <<~SQL
      SELECT o._source_id FROM data.spec_totals o
      LEFT JOIN (SELECT receiver_id, sum(amount_cents) AS total FROM data.spec_transfers GROUP BY 1) t ON t.receiver_id = o.id
      WHERE o.received_cents IS DISTINCT FROM COALESCE(t.total, 0)
    SQL

  end

  # Set before every example, not once: dotenv puts ENV back the way it was
  # at boot after each one.
  def self.url
    @url ||= ENV["AGENT_DATABASE_URL"].presence || begin
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      uri = URI.parse(config[:url].presence || "postgres://#{config[:host] || "localhost"}:#{config[:port] || 5432}")
      # Rails takes a DATABASE_URL apart, so the login has to be put back.
      if uri.userinfo.nil? && config[:username].present?
        uri.userinfo = [config[:username], config[:password]].compact.map { |part| URI.encode_www_form_component(part.to_s) }.join(":")
      end
      uri.path = "/#{config[:database]}_agents"
      uri.to_s
    end
    ENV["AGENT_DATABASE_URL"] = @url
  end

  def self.prepare!
    name = URI.parse(url).path.delete_prefix("/")
    connection = ActiveRecord::Base.connection
    connection.execute("CREATE DATABASE #{connection.quote_table_name(name)}") unless connection.select_value("SELECT 1 FROM pg_database WHERE datname = #{connection.quote(name)}")
  end

  module ClassMethods
    def agent_tables(*tables)
      before(:all) do
        @agent_tables = tables
        @synced = false
      end
    end
  end

  def run_as(user, sql, tier: AgentDb.tier_for(user), **)
    AgentDb::Query.new(user:, tier:).run(sql, **)
  end

  def rows_as(user, sql, **) = run_as(user, sql, **).rows

  # The stored row for a record, or nil.
  def agent_row(table, record)
    AgentDb::Connection.loader { |db| db.select_one("SELECT * FROM #{AgentDb::DATA_SCHEMA}.#{table.table_name} WHERE _source_id = #{record.id.to_i}") }
  end

  def agent_meta(table) = AgentDb::Freshness.state(table)
end

RSpec.configure do |config|
  config.extend AgentDbSpecSupport::ClassMethods, :agent_db
  config.include AgentDbSpecSupport, :agent_db
  config.include AuthorizationMatrix::Helpers, :agent_db

  config.before(:all, :agent_db) do
    ActiveRecord::Base.connection_pool.with_connection { AgentDbSpecSupport.prepare! }
  end

  config.before(:each, :agent_db) do
    AgentDbSpecSupport.url
    tables = @agent_tables.presence
    allow(AgentDb::Registry).to receive(:tables).and_return(tables) if tables

    unless @synced
      AgentDb::Schema.sync!
      @synced = true
    end

    AgentDb::Connection.loader do |db|
      AgentDb.tables.each { |table| db.execute("TRUNCATE #{AgentDb::DATA_SCHEMA}.#{table.table_name}") }
      db.execute("TRUNCATE #{AgentDb::META_SCHEMA}.access_sessions CASCADE")
      db.execute("UPDATE #{AgentDb::META_SCHEMA}.tables SET needs_rebuild = true, fresh_as_of = NULL, reconciled_at = NULL, unreconciled_rows = 0")
    end
  end
end
