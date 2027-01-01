# frozen_string_literal: true

# The agents database: a second Postgres that Rails fills with a small set of
# reviewed tables, which AI agents query with SQL. Agents never touch HCB's
# own database, and this one holds no credentials and no column nobody
# declared.
#
#   app/agent_tables/*_table.rb   what a person writes: one class per table
#   AgentDb::Schema               turns those classes into tables, views, roles
#   AgentDb::Refresher            renders rows from HCB's models and upserts them
#   AgentDb::Query                runs one agent SELECT as the caller's tier
#   AgentDb::Access               which organizations a person can read, live
#
# See app/agent_tables/README.md.
module AgentDb
  # Who is asking. Each tier is its own Postgres login role and its own schema
  # of views, so a column a tier can never see doesn't exist for it.
  #
  #   admin    HCB admins: every row, every column that's stored
  #   auditor  HCB auditors: every row, minus columns only admins see
  #   member   everyone else: rows of their organizations (and their own
  #            records), with columns their role in that organization hides
  #            returned as NULL and named in the row's `redacted` column
  TIERS = %i[admin auditor member].freeze

  ORG_ROLES = { reader: 1, member: 2, manager: 3 }.freeze

  # Where base tables and bookkeeping live. No agent role can read either.
  DATA_SCHEMA = "data"
  META_SCHEMA = "meta"

  class Error < StandardError; end
  class NotConfigured < Error; end

  class << self
    # The loader's connection string. Everything is off without it.
    def url = ENV["AGENT_DATABASE_URL"].presence

    def enabled? = url.present?

    def tables = Registry.tables # rubocop:disable Rails/Delegate

    def table(name) = Registry.fetch(name)

    # The tier a person's agent queries as, or nil for none. Asked on every
    # call, so losing a role takes effect on the next query.
    #
    # "Pretend not to be an admin" applies: an admin who is pretending is a
    # regular user here.
    def tier_for(user)
      return nil if user.nil? || user.locked?
      return :admin if user.admin?
      return :auditor if user.auditor?

      :member
    end

  end
end
