# frozen_string_literal: true

module AdminMcp
  module SqlBoundary
    ROLE = "admin_mcp_readonly"
    SCHEMA = "admin_mcp_sql"

    module_function

    def install!(connection)
      connection.transaction do
        search_path = connection.select_value("SHOW search_path")
        connection.execute("SET LOCAL search_path = pg_catalog, pg_temp")
        connection.execute(<<~SQL)
          DO $role$
          BEGIN
            CREATE ROLE #{ROLE} NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS;
          EXCEPTION WHEN duplicate_object THEN
            NULL;
          END
          $role$;
        SQL
        verify_role!(connection)
        connection.execute("GRANT #{ROLE} TO CURRENT_USER")
        connection.execute("CREATE SCHEMA IF NOT EXISTS #{SCHEMA}")
        connection.execute("REVOKE ALL ON SCHEMA #{SCHEMA} FROM PUBLIC, #{ROLE}")
        connection.execute("REVOKE ALL ON ALL TABLES IN SCHEMA #{SCHEMA} FROM PUBLIC, #{ROLE}")
        connection.execute("REVOKE ALL ON ALL TABLES IN SCHEMA public FROM #{ROLE}")
        %w[public information_schema].each do |schema|
          connection.execute("GRANT USAGE ON SCHEMA #{schema} TO CURRENT_USER")
          connection.execute("REVOKE ALL ON SCHEMA #{schema} FROM PUBLIC, #{ROLE}")
        end
        SqlReader.view_definitions(connection).each do |name, definition|
          view = connection.quote_table_name("#{SCHEMA}.#{name}")
          connection.execute("CREATE OR REPLACE VIEW #{view} WITH (security_barrier = true) AS #{definition}")
          connection.execute("GRANT SELECT ON #{view} TO #{ROLE}")
        end
        restrict_catalog!(connection)
        connection.execute("GRANT USAGE ON SCHEMA #{SCHEMA} TO #{ROLE}")
        connection.execute("SELECT pg_catalog.set_config('search_path', #{connection.quote(search_path)}, true)")
      end
    end

    def verify_role!(connection)
      safe = connection.select_value(<<~SQL)
        SELECT NOT (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolinherit OR rolreplication OR rolbypassrls)
          AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_auth_members WHERE member = pg_roles.oid)
        FROM pg_catalog.pg_roles WHERE rolname = '#{ROLE}'
      SQL
      raise "Unsafe PostgreSQL role #{ROLE}" unless safe
    end

    def restrict_catalog!(connection)
      catalog_relations = connection.select_values(<<~SQL)
        SELECT pg_catalog.quote_ident(relname)
        FROM pg_catalog.pg_class
        WHERE relnamespace = 'pg_catalog'::regnamespace AND relkind IN ('r', 'v', 'm', 'p', 'f')
          AND pg_catalog.has_any_column_privilege('#{ROLE}', oid, 'SELECT')
      SQL
      catalog_relations.each do |name|
        relation = "pg_catalog.#{name}"
        connection.execute("GRANT SELECT ON TABLE #{relation} TO CURRENT_USER")
        connection.execute("REVOKE SELECT ON TABLE #{relation} FROM PUBLIC, #{ROLE}")
      end

      functions = connection.select_all(<<~SQL)
        SELECT p.oid, p.proname, p.pronargs, p.oid::regprocedure::text AS signature
        FROM pg_catalog.pg_proc p
        WHERE p.pronamespace = 'pg_catalog'::regnamespace
          AND p.prokind IN ('f', 'w')
          AND pg_catalog.has_function_privilege('#{ROLE}', p.oid, 'EXECUTE')
      SQL
      functions.each do |function|
        next unless SqlReader.blocked_function?(function.fetch("proname"), function.fetch("pronargs"))

        signature = function.fetch("signature")
        connection.execute("GRANT EXECUTE ON FUNCTION #{signature} TO CURRENT_USER")
        connection.execute("REVOKE EXECUTE ON FUNCTION #{signature} FROM PUBLIC, #{ROLE}")
        oid = Integer(function.fetch("oid"))
        if connection.select_value("SELECT pg_catalog.has_function_privilege('#{ROLE}', #{oid}::oid, 'EXECUTE')")
          raise "Could not restrict a PostgreSQL function for #{ROLE}"
        end
      end
    end

  end
end
