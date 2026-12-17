# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP Blazer SQL tool", type: :request do
  let(:admin) { create(:user, :make_admin) }
  let(:auditor) { create(:user, :make_auditor) }
  let(:admin_app) do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    AdminMcpService::OauthApplication.find_or_create!
  end
  let(:token) { create(:api_token, user: admin, application: admin_app, scopes: AdminMcpController::READ_SCOPE) }

  def mcp(method, params = {}, tok: token)
    headers = {
      "Content-Type"  => "application/json",
      "Accept"        => "application/json, text/event-stream",
      "Authorization" => "Bearer #{tok.token}"
    }
    post("/admin/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_query(arguments = {}, tok: token)
    mcp("tools/call", { name: "run_blazer_query", arguments: }, tok:)["result"]
  end

  describe "query execution, caps, and auditing" do
    it "runs read-only SQL, audits to Blazer::Audit, caps rows in Postgres, and scrubs binary" do
      expect do
        @result = call_query({ sql: "SELECT 42 AS answer, true AS ok, E'\\\\xdeadbeef'::bytea AS raw" })
      end.to change(Blazer::Audit, :count).by(1)

      expect(@result["isError"]).to be_falsey
      expect(@result["structuredContent"]).to eq(
        "columns"   => ["answer", "ok", "raw"],
        "rows"      => [[42, true, "<binary 4 bytes>"]],
        "row_count" => 1,
        "truncated" => false
      )
      expect(Blazer::Audit.last).to have_attributes(user: admin, data_source: "main")

      capped = call_query({ sql: "SELECT generate_series(1, 5) AS n", limit: 2 })["structuredContent"]
      expect(capped).to eq("columns" => ["n"], "rows" => [[1], [2]], "row_count" => 2, "truncated" => true)

      stub_const("AdminMcpService::Tools::RunBlazerQuery::MAX_RESPONSE_BYTES", 50)
      byte_capped = call_query({ sql: "SELECT repeat('a', 30) AS pad, generate_series(1, 4) AS n", limit: 10 })["structuredContent"]
      expect(byte_capped["truncated"]).to be(true)
      expect(byte_capped["row_count"]).to be < 4
    end

    it "allows CTEs, information_schema tables/columns, auditors, and admins pretending not to be admin" do
      schema_res = call_query({ sql: "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'events'" })
      expect(schema_res["isError"]).to be_falsey
      expect(schema_res.dig("structuredContent", "rows")).to eq([["events"]])

      cte_res = call_query({ sql: "WITH x AS (SELECT 1 AS n) SELECT n FROM x" })
      expect(cte_res["isError"]).to be_falsey

      [auditor, create(:user, :make_admin, pretend_is_not_admin: true)].each do |staff|
        staff_token = create(:api_token, user: staff, application: admin_app, scopes: AdminMcpController::READ_SCOPE)
        expect(call_query({ sql: "SELECT 1" }, tok: staff_token)["isError"]).to be_falsey
      end
    end
  end

  describe "SQL hardening and credential exclusion" do
    it "rejects multi-statement SQL, writes, DDL, SET/COMMIT, locking clauses, and dangerous functions" do
      LoginCode.create!(user: admin)

      [
        "SELECT 1; SELECT 2",
        "COMMIT; UPDATE events SET name = 'x'",
        "SET statement_timeout = 0; SELECT 1",
        "INSERT INTO tags (label) VALUES ('x')",
        "UPDATE events SET name = 'x'",
        "DELETE FROM tags",
        "WITH x AS (DELETE FROM tags RETURNING id) SELECT * FROM x",
        "SELECT * INTO tmp_events FROM events",
        "SELECT * FROM events FOR UPDATE",
        "SELECT pg_sleep(10)",
        "SELECT set_config('statement_timeout', '0', false)",
        "SELECT current_setting('data_directory')",
        "SELECT query_to_xml('SELECT code FROM login_codes', true, false, '')",
        "SELECT * FROM ts_stat('SELECT to_tsvector(''simple'', code) FROM login_codes')",
        "SELECT * FROM pg_catalog.pg_stat_activity",
        "SELECT * FROM pg_stat_activity",
        "SELECT * FROM pg_settings",
        "SELECT * FROM information_schema.role_table_grants"
      ].each do |bad_sql|
        res = call_query({ sql: bad_sql })
        expect(res["isError"]).to be(true), "Expected rejection for: #{bad_sql}"
      end
    end

    it "blocks forbidden credential tables and strips restricted columns even on SELECT * and row_to_json" do
      %w[login_codes oauth_applications oauth_access_grants oauth_device_grants api_tokens user_sessions user_totps versions].each do |table|
        res = call_query({ sql: "SELECT * FROM #{table} LIMIT 1" })
        expect(res["isError"]).to be(true), "Expected #{table} to be blocked"
        expect(res.dig("content", 0, "text")).to include("restricted")
      end

      event = create(:event)
      donation_id = Donation.insert!(
        {
          event_id: event.id,
          name: "Donor",
          email: "donor@example.com",
          amount: 500,
          aasm_state: "pending",
          created_at: Time.current,
          updated_at: Time.current
        },
        returning: :id
      ).rows.first.first

      star = call_query({ sql: "SELECT * FROM donations WHERE id = #{donation_id}" })
      expect(star["isError"]).to be_falsey
      expect(star.dig("structuredContent", "columns")).not_to include("stripe_client_secret")

      row_json = call_query({ sql: "SELECT row_to_json(donations) AS payload FROM donations WHERE id = #{donation_id}" })
      expect(row_json["isError"]).to be_falsey
      payload = JSON.parse(row_json.dig("structuredContent", "rows", 0, 0).to_s)
      expect(payload).not_to have_key("stripe_client_secret")

      [
        "SELECT stripe_client_secret FROM donations",
        "SELECT d.stripe_client_secret FROM donations d",
        "SELECT birthday_ciphertext FROM users",
        "SELECT dkim_key FROM g_suites"
      ].each do |bad_sql|
        res = call_query({ sql: bad_sql })
        expect(res["isError"]).to be(true), "Expected rejection for: #{bad_sql}"
        expect(res.dig("content", 0, "text")).to include("restricted")
      end
    end

    it "never exposes ApplicationPolicy secret fields, ciphertext/bidx, or plaintext credential columns" do
      Rails.application.eager_load!
      leaks = []
      credential_pattern = /(?:^|_)(?:secret|password|token|code_digest|dkim_key|verification_key|private_key)(?:$|_)/i
      allowed_false_positives = Set.new(%w[events.enable_secret_santa])

      (ActiveRecord::Base.connection.tables - AdminMcpService::SqlGuard::FORBIDDEN_TABLES.to_a).each do |table|
        ActiveRecord::Base.connection.columns(table).map(&:name).each do |col|
          next if AdminMcpService::SqlGuard.excluded_column?(table, col)

          next unless col.end_with?("_ciphertext", "_bidx") ||
                      AdminMcpService::SqlGuard.secret_policy_columns.fetch(table, Set.new).include?(col) ||
                      (credential_pattern.match?(col) && !allowed_false_positives.include?("#{table}.#{col}"))

          leaks << "#{table}.#{col}"
        end
      end

      expect(leaks).to be_empty, "Exposed restricted columns: #{leaks.join(", ")}"
    end

    it "enforces PostgreSQL read-only transactions and extended-protocol single-statement execution" do
      AdminMcpService::Sql::Connection.with_read_only_connection do |conn|
        expect { conn.exec_params("INSERT INTO tags (label, created_at, updated_at) VALUES ($1, NOW(), NOW())", ["nope"]) }
          .to raise_error(PG::ReadOnlySqlTransaction)

        expect { conn.exec_params("SELECT 1; SELECT 2", []) }
          .to raise_error(PG::SyntaxError, /multiple commands/)
      end
    end

    it "rejects superuser or writable primary roles on dedicated connections" do
      fake_conn = instance_double(PG::Connection, finished?: false, close: nil)
      allow(PG).to receive(:connect).and_return(fake_conn)
      allow(fake_conn).to receive(:exec_params).and_return(
        [{ "rolsuper" => "f", "in_recovery" => "f", "can_write" => "t" }]
      )

      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("ADMIN_MCP_DATABASE_URL").and_return("postgres://writable@localhost/hcb")

      res = call_query({ sql: "SELECT 1" })
      expect(res["isError"]).to be(true)
      expect(res.dig("content", 0, "text")).to include("refuses to connect with a superuser or writable primary role")
    ensure
      AdminMcpService::Sql::Connection.reset_pool!
    end

    it "fails closed outside test when neither ADMIN_MCP_DATABASE_URL nor BLAZER_DATABASE_URL is configured" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(Rails.env).to receive(:test?).and_return(false)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("ADMIN_MCP_DATABASE_URL").and_return(nil)
      allow(ENV).to receive(:[]).with("BLAZER_DATABASE_URL").and_return(nil)

      res = call_query({ sql: "SELECT 1" })
      expect(res["isError"]).to be(true)
      expect(res.dig("content", 0, "text")).to include("ADMIN_MCP_DATABASE_URL")
    end

    it "acquires concurrency slots before rate limiting and fails closed when cache is unavailable" do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)
      stub_const("AdminMcpService::Tools::RunBlazerQuery::QUERIES_PER_MINUTE", 1)

      taken = AdminMcpService::Tools::RunBlazerQuery::SLOTS.drain_permits
      begin
        expect(call_query({ sql: "SELECT 1" }).dig("content", 0, "text")).to include("busy")
      ensure
        AdminMcpService::Tools::RunBlazerQuery::SLOTS.release(taken)
      end

      expect(call_query({ sql: "SELECT 1" })["isError"]).to be_falsey
      expect(call_query({ sql: "SELECT 1" }).dig("content", 0, "text")).to include("too quickly")

      allow(cache).to receive(:increment).and_return(nil)
      expect(call_query({ sql: "SELECT 1" }).dig("content", 0, "text")).to include("rate limiter is temporarily unavailable")
    end
  end
end
