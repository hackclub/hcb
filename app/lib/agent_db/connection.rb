# frozen_string_literal: true

module AgentDb
  # Connections to the agents database. The loader owns the tables and is the
  # only one that writes. Each tier reads through its own login role, which
  # owns nothing and can only see its schema of views.
  #
  # These are plain PG connections in their own small pools, not ActiveRecord
  # ones: nothing in HCB's models should be able to reach this database by
  # accident, and a tier's connection must log in as that tier.
  module Connection
    POOL_SIZE = { loader: 5, reader: 3 }.freeze
    MUTEX = Mutex.new

    # One connection, with the few things the rest of AgentDb asks of it.
    class Client
      attr_reader :raw

      # Building `types` reads Postgres's catalog, which a tier's role
      # can't, so a tier's connection is handed the loader's.
      def initialize(url, types: nil)
        @raw = PG.connect(url)
        @raw.type_map_for_results = types || PG::BasicTypeMapForResults.new(@raw)
        @raw.exec("SET client_min_messages = warning")
      end

      def types = raw.type_map_for_results

      def execute(sql) = raw.exec(sql)
      def select_all(sql) = raw.exec(sql).to_a
      def select_one(sql) = raw.exec(sql).first
      def select_rows(sql) = raw.exec(sql).values
      def select_values(sql) = raw.exec(sql).column_values(0)
      def select_value(sql) = raw.exec(sql).then { |result| result.getvalue(0, 0) if result.ntuples.positive? }

      def transaction
        return yield if @in_transaction

        begin
          @in_transaction = true
          raw.exec("BEGIN")
          result = yield
          raw.exec("COMMIT")
          result
        rescue Exception # rubocop:disable Lint/RescueException
          raw.exec("ROLLBACK") unless raw.finished?
          raise
        ensure
          @in_transaction = false
        end
      end

      def quote_name(name) = raw.quote_ident(name.to_s)

      # A Ruby value as a SQL literal.
      def quote(value)
        case value
        when nil then "NULL"
        when true then "TRUE"
        when false then "FALSE"
        when Integer, Float then value.to_s
        when BigDecimal then value.to_s("F")
        when Time, DateTime, ActiveSupport::TimeWithZone then "#{raw.escape_literal(value.to_time.utc.iso8601(6))}::timestamptz"
        when Date then "#{raw.escape_literal(value.iso8601)}::date"
        when Array then value.empty? ? "'{}'" : "ARRAY[#{value.map { |element| quote(element) }.join(", ")}]"
        when Hash then "#{raw.escape_literal(value.to_json)}::jsonb"
        else raw.escape_literal(value.to_s)
        end
      end

      def usable? = raw.status == PG::CONNECTION_OK && raw.transaction_status == PG::PQTRANS_IDLE

      delegate :close, to: :raw

    end

    module_function

    # Yields the loader's connection. Nested calls on one thread share it.
    def loader(&) = with(:loader, &)

    # Yields a connection logged in as the tier's role.
    def reader(tier, &) = with(tier, &)

    def role(tier) = "#{ENV.fetch("AGENT_DATABASE_ROLE_PREFIX", "hcb_agent")}_#{tier}"

    # Derived, so there's one secret to configure, not four.
    def role_password(tier)
      OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "agent_db/#{role(tier)}")
    end

    def database_name = URI.parse(AgentDb.url).path.delete_prefix("/")

    def url_for(name)
      return AgentDb.url if name == :loader

      uri = URI.parse(AgentDb.url)
      uri.user = role(name)
      uri.password = role_password(name)
      uri.to_s
    end

    def with(name)
      pool(name).with do |holder|
        holder[:client] = nil.tap { holder[:client]&.close rescue nil } unless holder[:client]&.usable? || holder[:depth].positive?
        holder[:client] ||= name == :loader ? Client.new(url_for(name)) : Client.new(url_for(name), types: loader(&:types))
        holder[:depth] += 1
        begin
          yield holder[:client]
        ensure
          holder[:depth] -= 1
        end
      end
    end

    def pool(name)
      raise NotConfigured, "AGENT_DATABASE_URL isn't set" unless AgentDb.enabled?

      @pools ||= {}
      @pools[name] || MUTEX.synchronize do
        @pools[name] ||= ConnectionPool.new(size: POOL_SIZE.fetch(name, POOL_SIZE[:reader]), timeout: 5) { { client: nil, depth: 0 } }
      end
    end

    def disconnect!
      MUTEX.synchronize do
        @pools&.each_value { |pool| pool.shutdown { |holder| holder[:client]&.close rescue nil } }
        @pools = {}
      end
    end
  end
end
