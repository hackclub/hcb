# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcpService::Sql::Validator do
  let(:column_lookup) do
    ->(table) { ActiveRecord::Base.connection.columns(table).map(&:name) }
  end

  def validate(sql)
    described_class.validate_and_rewrite(sql, column_lookup:)
  end

  describe "allowed queries" do
    it "accepts single SELECT, CTE, and WITH RECURSIVE queries on cataloged tables" do
      res = validate("SELECT id, name FROM events WHERE deleted_at IS NULL")
      expect(res.referenced_tables).to eq(["events"])
      expect(res.rewritten_sql).to include("public.events")

      cte = validate("WITH recent AS (SELECT id, event_id FROM ledger_items LIMIT 10) SELECT * FROM recent JOIN events e ON e.id = recent.event_id")
      expect(cte.referenced_tables).to eq(["events", "ledger_items"])

      recursive = validate("WITH RECURSIVE nums(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM nums WHERE n < 5) SELECT * FROM nums")
      expect(recursive.referenced_tables).to eq([])
    end

    it "rewrites tables with excluded columns into inline RangeSubselect projections" do
      res = validate("SELECT * FROM donations d JOIN events ON events.id = d.event_id")
      expect(res.rewritten_sql).to include("FROM (SELECT")
      expect(res.rewritten_sql).to include("FROM public.donations) d")
      expect(res.rewritten_sql).not_to include("stripe_client_secret")

      normalized = validate("SELECT public.donations.id FROM public.donations")
      expect(normalized.rewritten_sql).to include("donations.id")
      expect(normalized.rewritten_sql).not_to include("stripe_client_secret")
    end
  end

  describe "rejected queries" do
    it "rejects multi-statement SQL and non-SELECT statements" do
      [
        "SELECT 1; SELECT 2",
        "COMMIT; UPDATE events SET name = 'pwned'",
        "SET statement_timeout = 0; SELECT 1",
        "INSERT INTO tags (label) VALUES ('x')",
        "UPDATE events SET name = 'x'",
        "DELETE FROM tags",
        "DROP TABLE tags",
        "COPY events TO STDOUT",
        "SHOW all",
        "WITH x AS (DELETE FROM tags RETURNING id) SELECT * FROM x",
        "SELECT * INTO temp_events FROM events",
        "SELECT * FROM events FOR UPDATE",
        "SELECT * FROM events TABLESAMPLE SYSTEM (1)"
      ].each do |sql|
        expect { validate(sql) }.to raise_error(described_class::ValidationError), "Expected rejection for: #{sql}"
      end
    end

    it "rejects forbidden credential tables, system schemas, and suggests corrections for typos" do
      %w[
        login_codes oauth_applications oauth_access_grants oauth_device_grants
        api_tokens user_sessions user_totps versions admin_mcp_audit_logs
      ].each do |table|
        expect { validate("SELECT * FROM #{table}") }.to raise_error(described_class::ValidationError, /restricted/)
      end

      expect { validate("SELECT * FROM pg_catalog.pg_stat_activity") }.to raise_error(described_class::ValidationError, /Schema/)
      expect { validate("SELECT * FROM information_schema.tables") }.to raise_error(described_class::ValidationError, /Schema/)
      expect { validate("SELECT * FROM evnts") }.to raise_error(described_class::ValidationError, /Did you mean:.*events/)
    end

    it "rejects explicit references to excluded/encrypted columns" do
      [
        "SELECT stripe_client_secret FROM donations",
        "SELECT d.stripe_client_secret FROM donations d",
        "SELECT id FROM donations WHERE stripe_client_secret LIKE 'pi_%'",
        "SELECT birthday_ciphertext FROM users",
        "SELECT content_ciphertext FROM comments",
        "SELECT dkim_key FROM g_suites"
      ].each do |sql|
        expect { validate(sql) }.to raise_error(described_class::ValidationError, /restricted/), "Expected rejection for: #{sql}"
      end
    end

    it "rejects dangerous, sleep, config, filesystem, and dynamic-SQL functions" do
      [
        "SELECT pg_sleep(10)",
        "SELECT pg_catalog.pg_sleep(10)",
        "SELECT set_config('statement_timeout', '0', false)",
        "SELECT current_setting('data_directory')",
        "SELECT query_to_xml('SELECT code FROM login_codes', true, false, '')",
        "SELECT pg_read_file('/etc/passwd')",
        "SELECT * FROM pg_stat_activity()",
        "SELECT nextval('events_id_seq')",
        "SELECT dblink('dbname=hcb', 'SELECT 1')"
      ].each do |sql|
        expect { validate(sql) }.to raise_error(described_class::ValidationError, /not allowed/), "Expected rejection for: #{sql}"
      end
    end
  end
end
