# frozen_string_literal: true

require "rails_helper"

# The check a query passes before it reaches the database. What the database
# refuses on its own is in tiers_spec.rb.
RSpec.describe AgentDb::Allowlist, :agent_db do
  agent_tables SpecOrganizationsTable

  def check(sql, tier: :admin) = described_class.check!(sql, tier:)

  it "lets ordinary SQL through" do
    [
      "SELECT * FROM spec_organizations",
      "SELECT o.id, count(*) FILTER (WHERE o.name IS NOT NULL) OVER (PARTITION BY o.id) FROM spec_organizations AS o",
      "WITH recent AS (SELECT id, row_refreshed_at FROM spec_organizations) SELECT r.id FROM recent r JOIN spec_organizations o USING (id) ORDER BY r.row_refreshed_at DESC LIMIT 5 OFFSET 1",
      "SELECT date_trunc('month', row_refreshed_at) AS month, sum(member_count)::numeric / NULLIF(count(*), 0) FROM spec_organizations GROUP BY 1 HAVING count(*) > 1",
      "SELECT EXTRACT(year FROM row_refreshed_at), substring(name FROM 1 FOR 3), trim(name), row_refreshed_at AT TIME ZONE 'UTC' FROM spec_organizations WHERE name SIMILAR TO 'a%' OR name LIKE 'a!%' ESCAPE '!'",
      "SELECT COALESCE(name, 'none'), GREATEST(member_count, 1), CASE WHEN member_count > 1 THEN 'team' ELSE 'solo' END, CURRENT_DATE, name = ANY (ARRAY['a', 'b']) FROM spec_organizations",
      "SELECT day::date FROM generate_series(now() - interval '7 days', now(), interval '1 day') AS day",
      "SELECT id FROM spec_organizations WHERE id IN (SELECT id FROM spec_organizations) UNION ALL SELECT table_name FROM table_freshness",
      "SELECT pg_catalog.lower(name) FROM spec_organizations -- a comment at the end",
    ].each do |sql|
      expect(check(sql)).to be(true), sql
    end
  end

  it "says what it refused, so an agent can write the query another way" do
    {
      "SELECT * FROM events"                                                                         => /events isn't a table you can query\. HCB's code calls it events; here it's organizations/,
      "SELECT * FROM nothing_like_this"                                                              => /nothing_like_this isn't a table you can query\. Use describe_data/,
      "SELECT * FROM member.spec_organizations"                                                      => /without a schema: member\.spec_organizations isn't allowed/,
      "SELECT * FROM pg_catalog.pg_class"                                                            => /without a schema: pg_catalog\.pg_class/,
      "SELECT pg_relation_size('spec_organizations')"                                                => /pg_relation_size\(\) isn't a function agents can call/,
      "SELECT pg_catalog.pg_sleep(1)"                                                                => /pg_sleep\(\) isn't a function/,
      "SELECT public.count(1)"                                                                       => /public\.count\(\) isn't a function/,
      %(SELECT "COUNT"(1))                                                                           => /COUNT\(\) isn't a function/,
      "SELECT 'spec_organizations'::regclass"                                                        => /can't be cast to regclass/,
      "SELECT CAST('now' AS pg_catalog.regproc)"                                                     => /can't be cast to regproc/,
      "SELECT CURRENT_USER"                                                                          => /CURRENT_USER isn't available/,
      "SELECT * INTO copy FROM spec_organizations"                                                   => /SELECT INTO isn't allowed/,
      "SELECT * FROM spec_organizations FOR UPDATE"                                                  => /FOR UPDATE and FOR SHARE aren't allowed/,
      "SELECT * FROM spec_organizations TABLESAMPLE SYSTEM (1)"                                      => /TABLESAMPLE isn't allowed/,
      "SELECT * FROM spec_organizations LIMIT $1"                                                    => /\$1 has nothing to stand for/,
      "WITH pg_class AS (SELECT 1) SELECT * FROM pg_class"                                           => /can't be called pg_class/,
      %(WITH "PG_Stat_Activity" AS (SELECT 1) SELECT 1)                                              => /can't be called PG_Stat_Activity/,
      "WITH gone AS (DELETE FROM spec_organizations RETURNING 1) SELECT * FROM gone"                 => /Only SELECT is allowed/,
      "WITH more AS (INSERT INTO spec_organizations DEFAULT VALUES RETURNING 1) SELECT * FROM more"  => /Only SELECT is allowed/,
      "WITH changed AS (UPDATE spec_organizations SET name = 'x' RETURNING 1) SELECT * FROM changed" => /Only SELECT is allowed/,
      "DELETE FROM spec_organizations"                                                               => /Send one SELECT statement/,
      "SELECT 1; SELECT 2"                                                                           => /Send one SELECT statement/,
      "SET ROLE postgres"                                                                            => /Send one SELECT statement/,
      "TABLE pg_class"                                                                               => /pg_class isn't a table you can query/,
      "SELECT FROM WHERE"                                                                            => /syntax error.*Send one SELECT statement/,
    }.each do |sql, message|
      expect { check(sql) }.to raise_error(AgentDb::Query::Rejected, message), sql
    end
  end

  it "reads every part of a query, not only the FROM" do
    [
      "SELECT (SELECT reltuples FROM pg_class LIMIT 1) FROM spec_organizations",
      "SELECT id FROM spec_organizations o, LATERAL (SELECT relname FROM pg_class) c",
      "SELECT id FROM spec_organizations LIMIT (SELECT count(*) FROM pg_class)",
      "SELECT id FROM spec_organizations OFFSET (SELECT count(*) FROM pg_class)",
      "SELECT id FROM spec_organizations ORDER BY (SELECT reltuples FROM pg_class LIMIT 1)",
      "SELECT id FROM spec_organizations GROUP BY id HAVING count(*) > (SELECT count(*) FROM pg_class)",
      "SELECT id FROM spec_organizations WHERE EXISTS (SELECT 1 FROM pg_class)",
      "SELECT id FROM spec_organizations WHERE id IN (SELECT relname FROM pg_class)",
      "SELECT CASE WHEN true THEN (SELECT relname FROM pg_class LIMIT 1) END",
      "SELECT count(*) FILTER (WHERE EXISTS (SELECT 1 FROM pg_class)) FROM spec_organizations",
      "SELECT sum(1) OVER (ORDER BY (SELECT reltuples FROM pg_class LIMIT 1)) FROM spec_organizations",
      "SELECT id FROM spec_organizations UNION SELECT relname FROM pg_class",
      "SELECT * FROM (VALUES ((SELECT relname FROM pg_class LIMIT 1))) v",
      "WITH a AS (SELECT relname FROM pg_class) SELECT * FROM a",
      "SELECT id FROM spec_organizations o JOIN pg_class c ON c.relname = o.id",
      "SELECT (SELECT reltuples FROM pg_class LIMIT 1) FROM (WITH pg_class AS (SELECT 1) SELECT * FROM pg_class) x",
      "SELECT ARRAY(SELECT relname FROM pg_class)",
      "SELECT COALESCE((SELECT relname FROM pg_class LIMIT 1), 'x')",
    ].each do |sql|
      expect { check(sql) }.to raise_error(AgentDb::Query::Rejected, /pg_class/), sql
    end

    [
      "SELECT id FROM spec_organizations ORDER BY pg_relation_size('spec_organizations')",
      "SELECT id FROM spec_organizations LIMIT pg_backend_pid()",
      "SELECT count(*) FILTER (WHERE pg_sleep(1) IS NULL) FROM spec_organizations",
      "SELECT * FROM pg_stat_get_activity(NULL)",
      "SELECT * FROM ROWS FROM (generate_series(1, 2), pg_ls_dir('.')) AS t(a, b)",
      "SELECT lower(pg_read_file('/etc/passwd'))",
      "SELECT id FROM spec_organizations o JOIN LATERAL pg_stat_get_backend_activity(1) a ON true",
    ].each do |sql|
      expect { check(sql) }.to raise_error(AgentDb::Query::Rejected, /isn't a function agents can call/), sql
    end
  end

  it "only lets a tier name the tables it can see" do
    allow(AgentDb::Registry).to receive(:tables).and_return([SpecOrganizationsTable, Class.new(ApplicationTable) { def self.name = "SpecStaffOnlyTable" }])
    allow(AgentDb.table("spec_staff_only")).to receive(:visible_to_tier?) { |tier| tier != :member }

    expect(check("SELECT * FROM spec_staff_only", tier: :auditor)).to be(true)
    expect { check("SELECT * FROM spec_staff_only", tier: :member) }.to raise_error(AgentDb::Query::Rejected, /exists, but not for your access level/)
  end

  it "is asked before a query reaches the database, and the refusal is kept" do
    admin = authz_user(:admin, authz_org)
    server = MCP::Server.new(name: "hcb", tools: AgentDb::Tools::ALL, server_context: { hcb: McpService::Context.new(user: admin, token: nil) })
    allow(AgentDb::Connection).to receive(:reader).and_call_original

    response = JSON.parse(server.handle_json({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "query_data", arguments: { sql: "SELECT relname FROM pg_class", goal: "x" } } }.to_json))

    expect(response.dig("result", "isError")).to be(true)
    expect(response.dig("result", "content", 0, "text")).to include("pg_class isn't a table you can query")
    expect(AgentDb::Connection).not_to have_received(:reader)

    logged = AgentDb::Connection.loader { |db| db.select_one("SELECT * FROM meta.query_log ORDER BY id DESC LIMIT 1") }
    expect(logged).to include("tool" => "query_data", "sql" => "SELECT relname FROM pg_class")
    expect(logged["error"]).to include("pg_class isn't a table you can query")
  end
end
