# frozen_string_literal: true

module AgentDb
  # Makes the agents database match app/agent_tables: base tables, one schema
  # of views per tier, the tiers' login roles and what they may do.
  #
  # There are no migrations. `sync!` is safe to run on every deploy: it adds
  # and drops columns to match, rebuilds every view, and marks a table whose
  # class changed for regeneration. Nothing here is the only copy of anything,
  # so dropping a column or a table loses nothing.
  #
  # Two things only a superuser of the agents database's server can do: make
  # the tiers' login roles, and take Postgres's own catalog and functions
  # away from them. `sync!` does both when the loader is a superuser, as it is
  # in development. Where it isn't, `lock_down!` is run once by someone who is
  # (`bin/rails agent_db:lock_down`), and `sync!` then only checks it was
  # done: `verify!` fails the sync if a tier can reach anything it shouldn't.
  #
  # A tier's role is left with an allowlist, not a blocklist: it can read the
  # views in its own schema and nothing in pg_catalog or information_schema,
  # and it can call the functions in AgentDb::Allowlist, the ones behind
  # operators and casts, and no others. See README.md in app/agent_tables for
  # what the server itself has to be.
  module Schema
    INTERNAL_COLUMNS = {
      "_source_id"     => "bigint",
      "_refreshed_at"  => "timestamp with time zone",
      "_team_ids"      => "bigint[]",
      "_owner_user_id" => "bigint",
    }.freeze

    # The caller's access token, set by AgentDb::Query for the one
    # transaction a query runs in. Unset means no rows.
    #
    # A function in a view runs as whoever queries the view, and a tier's
    # role can't call current_setting. So the member schema has a function
    # of its own that reads the token as the loader, and the views call
    # that. The subquery makes Postgres read it once per query, not per row.
    TOKEN_FUNCTION = "member.access_token"
    TOKEN = "(SELECT #{TOKEN_FUNCTION}())".freeze

    # Where Postgres keeps what it knows about itself: every table's name
    # and size, who is connected and what they're running, the roles, the
    # server's files. A tier's role gets none of it.
    CATALOG_SCHEMAS = %w[pg_catalog information_schema].freeze

    # Logins a tier's role may hold at once across every Rails process.
    # Lower it until this many queries, each at the server's per-process
    # memory cap, fit in the server's memory.
    CONNECTION_LIMIT = Integer(ENV.fetch("AGENT_DATABASE_ROLE_CONNECTIONS", 10))

    ROLE_SETTINGS = {
      "default_transaction_read_only"       => "on",
      "statement_timeout"                   => "15s",
      "lock_timeout"                        => "2s",
      "idle_in_transaction_session_timeout" => "30s",
      "work_mem"                            => "32MB",
      "temp_file_limit"                     => "512MB",
      "jit"                                 => "off",
      # Each parallel worker and each hash gets its own work_mem.
      "max_parallel_workers_per_gather"     => "0",
      "hash_mem_multiplier"                 => "1",
      # Postgres doesn't keep the text of what these roles run, so there's
      # nothing for another session to read. meta.query_log is the record.
      "track_activities"                    => "off",
    }.freeze

    module_function

    def sync!
      Registry.validate!

      Connection.loader do |db|
        @db = db
        db.transaction { apply }
      ensure
        @db = nil
      end

      # A role's limits are read when it connects, so connections opened
      # before this sync still have the old ones. Other processes pick the
      # new ones up as their connections are replaced.
      Connection.disconnect!
      verify!
    end

    # The superuser's half, on its own. Run with AGENT_DATABASE_URL naming a
    # superuser, once per server and again after a Postgres major upgrade.
    def lock_down!
      Connection.loader do |db|
        @db = db
        raise Error, "#{db.select_value("SELECT current_user")} isn't a superuser of the agents database's server, so it can't lock it down" unless superuser?

        db.transaction { lock_down_server }
      ensure
        @db = nil
      end

      true
    end

    def apply
      if superuser?
        lock_down_server
      elsif (missing = missing_roles).any?
        raise Error, "The login roles #{missing.to_sentence} don't exist yet. Run `bin/rails agent_db:lock_down` once as a superuser of the agents database's server."
      end

      create_bookkeeping
      lock_down_schemas

      TIERS.each { |tier| execute "DROP SCHEMA IF EXISTS #{tier} CASCADE" }
      drop_removed_tables
      AgentDb.tables.each { |table| sync_base_table(table) }
      TIERS.each { |tier| create_tier_schema(tier) }

      record_definitions
    end

    # Each tier role: what it is and what it can reach. Raises if a role
    # could read a base table or any of Postgres's catalog, or call a
    # function that isn't on the allowlist.
    #
    # It matters because a REVOKE the loader isn't allowed to make only
    # warns. On a server where the loader doesn't own Postgres's built-in
    # functions (any managed Postgres), `sync!` would otherwise finish with
    # every one of them still callable.
    def verify!
      Connection.loader do |db|
        TIERS.each do |tier|
          role = db.quote(Connection.role(tier))
          flags = db.select_one(<<~SQL)
            SELECT r.rolsuper AS superuser,
                   has_schema_privilege(r.rolname, '#{DATA_SCHEMA}', 'USAGE') AS data_usage,
                   has_schema_privilege(r.rolname, '#{META_SCHEMA}', 'USAGE') AS meta_usage,
                   has_schema_privilege(r.rolname, 'public', 'USAGE') AS public_usage,
                   has_database_privilege(r.rolname, current_database(), 'CREATE') AS can_create,
                   has_database_privilege(r.rolname, current_database(), 'TEMP') AS can_temp
            FROM pg_catalog.pg_roles r WHERE r.rolname = #{role}
          SQL
          functions = db.select_values(reachable_functions_sql(role))
          relations = db.select_values(reachable_relations_sql(role))

          problems = []
          problems << "is a superuser" if flags["superuser"]
          problems << "can use the #{DATA_SCHEMA} schema" if flags["data_usage"]
          problems << "can use the #{META_SCHEMA} schema" if flags["meta_usage"]
          problems << "can use the public schema" if flags["public_usage"]
          problems << "can create objects" if flags["can_create"]
          problems << "can create temporary tables" if flags["can_temp"]
          problems.concat(wrong_settings(tier))
          if functions.any? || relations.any?
            problems << "can still reach #{(functions + relations).first(8).to_sentence}#{" and #{functions.size + relations.size - 8} more" if functions.size + relations.size > 8}. " \
                        "Only a superuser can take these away. Run `bin/rails agent_db:lock_down` once as a superuser of the agents database's server, " \
                        "and again after a Postgres major upgrade"
          end
          raise Error, "#{Connection.role(tier)} #{problems.to_sentence}" if problems.any?
        end
      end
      true
    end

    # The limits a tier's queries run under, read from inside its session.
    # SHOW, because the role can't call current_setting or read pg_settings.
    def wrong_settings(tier)
      wanted = ROLE_SETTINGS.merge("search_path" => tier.to_s)
      actual = Connection.reader(tier) { |db| wanted.keys.index_with { |name| db.select_value("SHOW #{name}") } }
      wanted.filter_map { |name, value| "has #{name} set to #{actual[name]}, not #{value}" unless actual[name] == value }
    end

    def superuser? = @db.select_value("SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = current_user")

    def missing_roles
      roles = TIERS.map { |tier| Connection.role(tier) }
      roles - @db.select_values("SELECT rolname FROM pg_catalog.pg_roles WHERE rolname IN (#{roles.map { |role| quote(role) }.join(", ")})")
    end

    # The built-in functions a tier's role may call: the named list, and the
    # ones Postgres runs for an operator (`=`, `||`, `LIKE`) or a cast
    # (`::numeric`). Casts to the reg* types are left out: they look names
    # up in the catalog.
    def allowed_functions_sql
      <<~SQL
        SELECT p.oid FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'pg_catalog'
          AND (p.proname IN (#{Allowlist::FUNCTIONS.map { |name| "'#{name}'" }.join(", ")})
               OR p.oid IN (SELECT o.oprcode FROM pg_catalog.pg_operator o)
               OR p.oid IN (SELECT c.castfunc FROM pg_catalog.pg_cast c WHERE c.casttarget::regtype::text NOT LIKE 'reg%'))
      SQL
    end

    def reachable_functions_sql(role)
      <<~SQL
        SELECT p.oid::regprocedure::text FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname IN (#{CATALOG_SCHEMAS.map { |schema| "'#{schema}'" }.join(", ")})
          AND has_function_privilege(#{role}, p.oid, 'EXECUTE')
          AND p.oid NOT IN (#{allowed_functions_sql})
        ORDER BY 1
      SQL
    end

    def reachable_relations_sql(role)
      <<~SQL
        SELECT format('%I.%I', n.nspname, c.relname) FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN (#{CATALOG_SCHEMAS.map { |schema| "'#{schema}'" }.join(", ")})
          AND c.relkind IN ('r', 'v', 'm', 'f', 'p')
          AND has_any_column_privilege(#{role}, c.oid, 'SELECT')
        ORDER BY 1
      SQL
    end

    def create_bookkeeping
      execute "CREATE SCHEMA IF NOT EXISTS #{DATA_SCHEMA}"
      execute "CREATE SCHEMA IF NOT EXISTS #{META_SCHEMA}"
      execute <<~SQL
        CREATE TABLE IF NOT EXISTS #{META_SCHEMA}.tables (
          name text PRIMARY KEY,
          description text,
          digest text,
          needs_rebuild boolean NOT NULL DEFAULT true,
          stale_after_seconds integer NOT NULL,
          fresh_as_of timestamptz,
          reconciled_at timestamptz,
          row_count bigint,
          last_refresh_seconds numeric,
          last_error text,
          last_error_at timestamptz
        )
      SQL
      execute "ALTER TABLE #{META_SCHEMA}.tables ADD COLUMN IF NOT EXISTS unreconciled_rows bigint NOT NULL DEFAULT 0"
      execute <<~SQL
        CREATE TABLE IF NOT EXISTS #{META_SCHEMA}.access_sessions (
          token uuid PRIMARY KEY,
          user_id bigint NOT NULL,
          expires_at timestamptz NOT NULL
        )
      SQL
      execute <<~SQL
        CREATE TABLE IF NOT EXISTS #{META_SCHEMA}.access_grants (
          token uuid NOT NULL REFERENCES #{META_SCHEMA}.access_sessions (token) ON DELETE CASCADE,
          organization_id bigint NOT NULL,
          role smallint NOT NULL,
          PRIMARY KEY (token, organization_id)
        )
      SQL
      execute <<~SQL
        CREATE TABLE IF NOT EXISTS #{META_SCHEMA}.query_log (
          id bigserial PRIMARY KEY,
          created_at timestamptz NOT NULL DEFAULT now(),
          user_id bigint,
          api_token_id bigint,
          tier text NOT NULL,
          tool text NOT NULL,
          goal text,
          sql text,
          tables text[],
          row_count integer,
          truncated boolean,
          duration_ms integer,
          error text
        )
      SQL
    end

    def create_roles
      TIERS.each do |tier|
        role = quote_name(Connection.role(tier))
        execute <<~SQL
          DO $$ BEGIN
            IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = #{quote(Connection.role(tier))}) THEN
              CREATE ROLE #{role};
            END IF;
          END $$
        SQL
        execute "ALTER ROLE #{role} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS CONNECTION LIMIT #{CONNECTION_LIMIT} PASSWORD #{quote(Connection.role_password(tier))}"
        ROLE_SETTINGS.merge("search_path" => tier.to_s).each do |setting, value|
          execute "ALTER ROLE #{role} IN DATABASE #{database} SET #{setting} = #{quote(value)}"
        end
      end
    end

    # What needs a superuser: the roles, and Postgres's own catalog and
    # functions, which belong to whoever set the server up. Everything is
    # taken from everyone, and then the loader (the database's owner) gets
    # it all back and the tiers get the allowlist. Postgres doesn't need a
    # role to hold any of this to run that role's queries.
    def lock_down_server
      create_roles
      roles = TIERS.map { |tier| quote_name(Connection.role(tier)) }.join(", ")
      owner = quote_name(@db.select_value("SELECT pg_catalog.pg_get_userbyid(datdba) FROM pg_catalog.pg_database WHERE datname = current_database()"))
      schemas = CATALOG_SCHEMAS.join(", ")

      execute "REVOKE ALL ON SCHEMA public FROM PUBLIC"

      execute "REVOKE ALL ON ALL TABLES IN SCHEMA #{schemas} FROM PUBLIC, #{roles}"
      execute "GRANT SELECT ON ALL TABLES IN SCHEMA #{schemas} TO #{owner}"

      execute "REVOKE ALL ON ALL ROUTINES IN SCHEMA #{schemas} FROM PUBLIC, #{roles}"
      execute "GRANT EXECUTE ON ALL ROUTINES IN SCHEMA #{schemas} TO #{owner}"
      @db.select_values("SELECT f.oid::regprocedure::text FROM (#{allowed_functions_sql}) f").each_slice(200) do |functions|
        execute "GRANT EXECUTE ON ROUTINE #{functions.join(", ")} TO #{roles}"
      end
    end

    # What the database's owner can do, and does on every sync.
    def lock_down_schemas
      roles = TIERS.map { |tier| quote_name(Connection.role(tier)) }.join(", ")

      execute "REVOKE ALL ON DATABASE #{database} FROM PUBLIC"
      execute "GRANT CONNECT ON DATABASE #{database} TO #{roles}"
      execute "REVOKE ALL ON SCHEMA #{DATA_SCHEMA}, #{META_SCHEMA} FROM PUBLIC"
      execute "REVOKE ALL ON ALL TABLES IN SCHEMA #{DATA_SCHEMA}, #{META_SCHEMA} FROM PUBLIC, #{roles}"
    end

    def drop_removed_tables
      existing = @db.select_values("SELECT tablename FROM pg_catalog.pg_tables WHERE schemaname = #{quote(DATA_SCHEMA)}")
      (existing - AgentDb.tables.map(&:table_name)).each do |name|
        execute "DROP TABLE #{DATA_SCHEMA}.#{quote_name(name)}"
        execute "DELETE FROM #{META_SCHEMA}.tables WHERE name = #{quote(name)}"
      end
    end

    def sync_base_table(table)
      name = "#{DATA_SCHEMA}.#{quote_name(table.table_name)}"
      wanted = wanted_columns(table)

      execute "CREATE TABLE IF NOT EXISTS #{name} (_source_id bigint PRIMARY KEY, _refreshed_at timestamptz NOT NULL DEFAULT now())"

      actual = @db.select_rows(<<~SQL).to_h
        SELECT a.attname, pg_catalog.format_type(a.atttypid, a.atttypmod)
        FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = #{quote(name)}::regclass AND a.attnum > 0 AND NOT a.attisdropped
      SQL

      (actual.keys - wanted.keys).each { |column| execute "ALTER TABLE #{name} DROP COLUMN #{quote_name(column)}" }
      wanted.each do |column, type|
        next if actual[column] == type

        execute "ALTER TABLE #{name} DROP COLUMN #{quote_name(column)}" if actual.key?(column)
        execute "ALTER TABLE #{name} ADD COLUMN #{quote_name(column)} #{type}"
      end

      indexed = %w[id _owner_user_id _refreshed_at] + table.stored_columns.select(&:references).map(&:name)
      (indexed & wanted.keys).each do |column|
        unique = column == "id" ? "UNIQUE" : ""
        execute "CREATE #{unique} INDEX IF NOT EXISTS #{quote_name("#{table.table_name}_#{column}")} ON #{name} (#{quote_name(column)})"
      end
      # One plain index per organization on the row. An index over the whole
      # array was 30 times slower for someone in 1,500 organizations.
      table.teams.each do |team|
        execute "CREATE INDEX IF NOT EXISTS #{quote_name("#{table.table_name}__team_#{team.position}")} ON #{name} ((_team_ids[#{team.position}]))"
      end
    end

    def wanted_columns(table)
      columns = INTERNAL_COLUMNS.slice("_source_id", "_refreshed_at")
      columns["_team_ids"] = "bigint[]" if table.teams.any?
      columns["_owner_user_id"] = "bigint" if table.own_rows_rule
      table.stored_columns.each { |column| columns[column.name] = full_type(column.sql_type) }
      columns
    end

    def full_type(sql_type) = sql_type == "timestamptz" ? "timestamp with time zone" : sql_type

    def create_tier_schema(tier)
      role = quote_name(Connection.role(tier))
      execute "CREATE SCHEMA #{tier}"
      create_token_function(role) if tier == :member

      visible = AgentDb.tables.select { |table| table.visible_to_tier?(tier) }
      visible.each do |table|
        view = "#{tier}.#{quote_name(table.table_name)}"
        execute tier == :member ? member_view_sql(table, view) : staff_view_sql(table, view, tier)
        execute "COMMENT ON VIEW #{view} IS #{quote(table.description)}"
        table.columns_for(tier).each do |column|
          execute "COMMENT ON COLUMN #{view}.#{quote_name(column.name)} IS #{quote(column.description)}"
        end
      end

      names = visible.map { |table| quote(table.table_name) }.join(", ").presence || "NULL"
      execute <<~SQL
        CREATE VIEW #{tier}.table_freshness AS
        SELECT name AS table_name, fresh_as_of, reconciled_at,
               round(extract(epoch FROM now() - fresh_as_of))::integer AS age_seconds,
               stale_after_seconds,
               (fresh_as_of IS NULL OR now() - fresh_as_of > make_interval(secs => stale_after_seconds)) AS is_stale,
               needs_rebuild AS is_rebuilding,
               unreconciled_rows
        FROM #{META_SCHEMA}.tables WHERE name IN (#{names})
      SQL
      execute "COMMENT ON VIEW #{tier}.table_freshness IS 'How current each table is. fresh_as_of: every change HCB saved before this time is in the table. reconciled_at: when the table was last rebuilt from scratch. unreconciled_rows: rows whose figures still disagree with the tables they come from after being redone; 0 is normal.'"

      execute "GRANT USAGE ON SCHEMA #{tier} TO #{role}"
      execute "GRANT SELECT ON ALL TABLES IN SCHEMA #{tier} TO #{role}"
    end

    # Reads the access token as the loader, for views queried by a role
    # that can't read settings. The fixed search_path keeps a caller from
    # putting its own current_setting in front of Postgres's.
    def create_token_function(role)
      execute <<~SQL
        CREATE FUNCTION #{TOKEN_FUNCTION}() RETURNS uuid
        LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
        AS $$ SELECT NULLIF(current_setting('hcb.access_token', true), '')::uuid $$
      SQL
      execute "REVOKE ALL ON FUNCTION #{TOKEN_FUNCTION}() FROM PUBLIC"
      execute "GRANT EXECUTE ON FUNCTION #{TOKEN_FUNCTION}() TO #{role}"
    end

    def staff_view_sql(table, view, tier)
      columns = table.columns_for(tier).map { |column| "t.#{quote_name(column.name)}" }
      <<~SQL
        CREATE VIEW #{view} AS
        SELECT #{columns.join(", ")}, t._refreshed_at AS row_refreshed_at
        FROM #{DATA_SCHEMA}.#{quote_name(table.table_name)} t
      SQL
    end

    # A member sees a row through their role in one of its organizations
    # (found in the grants Rails wrote for this one query) or because the row
    # is their own. Columns that need a higher role than they hold on that
    # row come back NULL and are named in `redacted`.
    #
    # A row can belong to several organizations: _team_ids holds one per
    # `team_rows`, in order. The person's role in each is joined separately,
    # so a column can count their highest role in any of them or, with
    # `of:`, their role in one.
    #
    # security_barrier keeps a query's own conditions from running against
    # rows the view filters out, which is how a filtered row's values would
    # otherwise leak through an error message.
    def member_view_sql(table, view)
      teams = table.teams
      own = table.own_rows_rule

      me = "(SELECT s.user_id FROM #{META_SCHEMA}.access_sessions s WHERE s.token = #{TOKEN} AND s.expires_at > now())"
      role_in = ->(team) { "COALESCE(g#{team.position}.role, 0)" }
      own_level = own ? "CASE WHEN t._owner_user_id = #{me} THEN #{own[:level]} ELSE 0 END" : "0"
      highest = "GREATEST(#{[*teams.map(&role_in), own_level].join(", ")})"
      # `of:` counts the role in that organization and nothing else: owning
      # the row doesn't open one side's columns.
      level = ->(column) { column.of ? role_in.call(table.team(column.of)) : highest }

      masked = table.columns_for(:member).select { |column| column.team_level > 1 || column.of }
      columns = table.columns_for(:member).map do |column|
        name = quote_name(column.name)
        masked.include?(column) ? "CASE WHEN #{level.call(column)} >= #{column.team_level} THEN t.#{name} END AS #{name}" : "t.#{name}"
      end
      redacted = masked.map { |column| "CASE WHEN #{level.call(column)} < #{column.team_level} THEN #{quote(column.name)} END" }
      redacted_sql = redacted.any? ? "array_remove(ARRAY[#{redacted.join(", ")}], NULL)::text[]" : "ARRAY[]::text[]"

      conditions = []
      if teams.any?
        # The person's organizations are looked up once per query and each
        # position is answered from its own index. Each asks for its own role.
        teams.each do |team|
          conditions << "t._team_ids[#{team.position}] = ANY (ARRAY(SELECT a.organization_id FROM #{META_SCHEMA}.access_grants a JOIN #{META_SCHEMA}.access_sessions s USING (token) WHERE a.token = #{TOKEN} AND s.expires_at > now() AND a.role >= #{team.min_level}))"
        end
      end
      conditions << "t._owner_user_id = #{me}" if own

      joins = teams.map do |team|
        "LEFT JOIN #{META_SCHEMA}.access_grants g#{team.position} ON g#{team.position}.token = #{TOKEN} AND g#{team.position}.organization_id = t._team_ids[#{team.position}]"
      end

      <<~SQL
        CREATE VIEW #{view} WITH (security_barrier = true) AS
        SELECT #{columns.join(", ")}, #{redacted_sql} AS redacted, t._refreshed_at AS row_refreshed_at
        FROM #{DATA_SCHEMA}.#{quote_name(table.table_name)} t
        #{joins.join("\n")}
        WHERE #{conditions.join(" OR ")}
      SQL
    end

    def record_definitions
      AgentDb.tables.each do |table|
        execute <<~SQL
          INSERT INTO #{META_SCHEMA}.tables (name, description, digest, stale_after_seconds, needs_rebuild)
          VALUES (#{quote(table.table_name)}, #{quote(table.description)}, #{quote(table.digest)}, #{table.stale_after.to_i}, true)
          ON CONFLICT (name) DO UPDATE SET
            description = EXCLUDED.description,
            stale_after_seconds = EXCLUDED.stale_after_seconds,
            needs_rebuild = #{META_SCHEMA}.tables.needs_rebuild OR #{META_SCHEMA}.tables.digest IS DISTINCT FROM EXCLUDED.digest,
            digest = EXCLUDED.digest
        SQL
      end
    end

    # rubocop:disable Rails/Delegate -- these are module functions
    def execute(sql) = @db.execute(sql)
    def quote(value) = @db.quote(value)
    def quote_name(name) = @db.quote_name(name)
    # rubocop:enable Rails/Delegate
    def database = quote_name(Connection.database_name)
  end
end
