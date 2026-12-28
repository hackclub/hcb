# frozen_string_literal: true

module AdminMcp
  # The virtual tables one connection can query, and what's in them.
  #
  # A table is a description plus the SELECT that stands in for it. Reader puts
  # those SELECTs in front of the agent's query as CTEs, so a rule written here
  # (which rows, which columns, what's hidden) holds for any SQL at all.
  class Catalog
    Column = Data.define(:name, :sql, :note, :kind, :model, :attribute) do
      def sensitive? = kind == :sensitive
      # Typed by whoever, inside HCB or out. Never an instruction.
      def user_written? = kind.in?(%i[user_written encrypted])
    end

    class Table
      attr_reader :name, :about, :group, :columns, :requires, :withheld, :examples

      def initialize(name, about, group:)
        @name = name.to_s
        @about = about
        @group = group
        @columns = []
        @conditions = []
        @requires = []
        @withheld = []
        @examples = []
      end

      def from(sql) = @from = sql
      def where(sql) = @conditions << sql
      def rows(&block) = @rows = block
      def example(sql) = @examples << sql
      # Names of columns that exist but are never shown: credentials (R2).
      def withhold(*names) = @withheld.concat(names.map(&:to_s))
      # Only for people who aren't staff. Staff already see these rows elsewhere.
      def for_regular_users = @for_regular_users = true
      # Other virtual tables this one is written in terms of. It then sees only
      # what they show, so it needs no row rules of its own.
      def built_from(*tables) = @requires = tables.map(&:to_s)

      def column(name, sql, note = nil, kind: :plain, model: nil, attribute: name)
        @columns << Column.new(name: name.to_s, sql:, note:, kind:, model:, attribute: attribute.to_s)
      end

      def staff(name, sql, note = nil) = column(name, sql, note, kind: :staff)
      def user_written(name, sql, note = nil) = column(name, sql, note, kind: :user_written)

      # Hidden until the agent's person agrees to share it (R7). `present` says
      # whether there's a value at all, so the agent can tell hidden from empty.
      def sensitive(name, model, present:, attribute: name, note: nil)
        column(name, present, note, kind: :sensitive, model:, attribute:)
      end

      # Encrypted in the database but not sensitive: filled in after the query.
      def encrypted(name, model, present:, attribute: name, note: nil)
        column(name, present, note, kind: :encrypted, model:, attribute:)
      end

      def available?(access)
        return !access.staff? && !access.limited? if @for_regular_users

        !access.filtered? || @requires.any? || (@rows.present? && @rows.call(access) != false)
      end

      # Whether this table leaves rows out for this agent, whoever its person is.
      # A person's own records (their calls, requests and dashboards) do, even for staff.
      def narrowed?(access) = @rows&.call(access).present?

      def columns_for(access) = access.staff? ? @columns : @columns.reject { |column| column.kind == :staff }

      def column_named(name) = @columns.find { |column| column.name == name }

      def linkable?(access) = columns_for(access).any? { |column| column.name == "url" }

      def to_sql(access)
        condition = @rows&.call(access)
        conditions = [*@conditions, (condition if condition)].compact
        select = columns_for(access).map { |column| "#{expression(column)} AS #{column.name}" }

        "SELECT #{select.join(", ")} FROM #{@from}#{" WHERE #{conditions.map { |c| "(#{c})" }.join(" AND ")}" if conditions.any?}"
      end

      private

      # Sensitive and encrypted cells are a marker, not the value. The value
      # never enters the database query, so no SQL can work it out (see Cells).
      def expression(column)
        case column.kind
        when :sensitive then marker("hidden", column)
        when :encrypted then marker("text", column)
        else column.sql
        end
      end

      def marker(kind, column)
        "CASE WHEN #{column.sql} THEN '#{Cells::OPEN}#{kind} #{name}.#{column.name} #' || (#{column_named("id").sql}) || '#{Cells::CLOSE}' END"
      end

    end

    # What agents can reach for that isn't here, and why (R2).
    CREDENTIAL_TABLES = %w[
      api_tokens oauth_applications oauth_access_grants oauth_device_grants logins login_codes login_attempts
      user_sessions user_totps user_backup_codes user_email_updates webauthn_credentials
      console1984_commands console1984_sensitive_accesses console1984_sessions console1984_users audits1984_audits
      blazer_queries blazer_audits blazer_checks blazer_dashboards blazer_dashboard_queries
      twilio_messages outgoing_twilio_messages action_mailbox_inbound_emails versions flipper_features flipper_gates
    ].freeze

    BUILDING = Monitor.new

    class << self
      # Locked, since building isn't safe in two requests at once.
      def tables = @tables || BUILDING.synchronize { @tables ||= build }
      # Rebuilt when code reloads in development, since the constant is.
      def build = [Tables, RawTables, Reviews, OwnRecords].reduce({}) { |all, source| source.add_to(all) }

      def base_url = Rails.application.routes.url_helpers.root_url.chomp("/")

    end

    attr_reader :access

    def initialize(access)
      @access = access
    end

    def all = @all ||= self.class.tables.select { |_, table| usable?(table) }

    def known?(name) = self.class.tables.key?(name)

    def fetch(name)
      all[name] || raise(Error, missing_message(name))
    end

    # The CTEs `names` need, in an order Postgres accepts.
    def with_requirements(names)
      ordered = []
      visit = ->(name) do
        next if ordered.include?(name)

        table = self.class.tables.fetch(name)
        table.requires.each(&visit)
        ordered << name
      end
      names.each(&visit)
      ordered.map { |name| self.class.tables.fetch(name) }
    end

    private

    # A table built from others is usable when all of those are.
    def usable?(table)
      table.available?(access) && table.requires.all? { |name| usable?(self.class.tables.fetch(name)) }
    end

    def missing_message(name)
      return "#{name} holds credentials or raw messages, so agents never get it. For who uses which app, see app_connections. For changes over time, see history." if CREDENTIAL_TABLES.include?(name)
      return "#{name} isn't available to this agent: #{access.staff? ? "it's limited to chosen records" : "it's staff only, and this agent is acting as a regular user"}." if known?(name)

      close = DidYouMean::SpellChecker.new(dictionary: all.keys).correct(name)
      renamed = { "events" => "organizations", "disbursements" => "transfers", "ledger_items" => "transactions", "hcb_codes" => "transactions", "stripe_cards" => "cards", "organizer_positions" => "memberships", "increase_checks" => "checks", "event_applications" => "applications", "sponsors" => "contacts", "event_affiliations" => "affiliations" }[name]
      suggestion = renamed || close.first
      "There's no table called #{name}.#{" Did you mean #{suggestion}?" if suggestion} Call `describe` for the full list."
    end

  end
end
