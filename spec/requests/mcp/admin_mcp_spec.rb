# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP SQL-first tools", type: :request do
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

  def call_tool(name, arguments = {}, tok: token)
    mcp("tools/call", { name:, arguments: }, tok:)["result"]
  end

  describe "schema_overview" do
    it "lists cataloged tables filtered by domain or search, omits columns, excludes forbidden tables, and logs audit" do
      expect do
        @result = call_tool("schema_overview", { domain: "organizations", search: "event" })
      end.to change(AdminMcpAuditLog, :count).by(1)

      expect(@result["isError"]).to be_falsey
      body = @result["structuredContent"]
      names = body["tables"].map { |t| t["table"] }
      expect(names).to include("events")
      expect(body["tables"].first).not_to have_key("columns")
      expect(body["tables"].find { |t| t["table"] == "events" }).to include("primary_key" => "id", "url_template" => "/{id}")

      all_names = call_tool("schema_overview")["structuredContent"]["tables"].map { |t| t["table"] }
      expect(all_names).not_to include("login_codes", "oauth_applications", "oauth_access_grants", "api_tokens", "admin_mcp_audit_logs")

      expect(AdminMcpAuditLog.last).to have_attributes(user: admin, api_token: token, tool_name: "schema_overview", status: "ok")
    end

    it "allows auditors and admins pretending not to be admin" do
      pretending_admin = create(:user, :make_admin, pretend_is_not_admin: true)
      [auditor, pretending_admin].each do |staff|
        staff_token = create(:api_token, user: staff, application: admin_app, scopes: AdminMcpController::READ_SCOPE)
        expect(call_tool("schema_overview", { domain: "users" }, tok: staff_token)["isError"]).to be_falsey
      end
    end
  end

  describe "describe_table" do
    it "returns exact allowed columns, enums, and indexes while hiding secret and encrypted columns" do
      result = call_tool("describe_table", { tables: ["users", "donations"] })
      expect(result["isError"]).to be_falsey

      by_name = result["structuredContent"]["tables"].index_by { |t| t["table"] }

      users_cols = by_name["users"]["columns"].map { |c| c["name"] }
      expect(users_cols).to include("id", "email", "access_level")
      expect(users_cols).not_to include("birthday_ciphertext", "webauthn_id")
      expect(by_name["users"]["excluded_column_count"]).to be >= 2

      access_level_col = by_name["users"]["columns"].find { |c| c["name"] == "access_level" }
      expect(access_level_col["enum"]).to include("admin" => 1, "auditor" => 3)

      donations_cols = by_name["donations"]["columns"].map { |c| c["name"] }
      expect(donations_cols).to include("id", "amount", "event_id")
      expect(donations_cols).not_to include("stripe_client_secret")
    end

    it "rejects forbidden tables and suggests close matches for typos" do
      forbidden = call_tool("describe_table", { table: "login_codes" })
      expect(forbidden["isError"]).to be(true)
      expect(forbidden.dig("content", 0, "text")).to include("restricted")

      typo = call_tool("describe_table", { table: "evnts" })
      expect(typo["isError"]).to be(true)
      expect(typo.dig("content", 0, "text")).to include("events")
    end
  end

  describe "sql" do
    it "runs read-only SQL with CSV default, JSON/NDJSON options, freshness metadata, binary scrubbing, and audit logging" do
      expect do
        @csv = call_tool("sql", { query: "SELECT 42 AS answer, 'hello' AS greeting, E'\\\\xdeadbeef'::bytea AS raw" })
      end.to change(AdminMcpAuditLog, :count).by(1)

      expect(@csv["isError"]).to be_falsey
      expect(@csv["structuredContent"]).to include(
        "format"    => "csv",
        "columns"   => ["answer", "greeting", "raw"],
        "row_count" => 1,
        "has_more"  => false,
        "data"      => "answer,greeting,raw\n42,hello,<binary 4 bytes>\n"
      )
      expect(@csv["structuredContent"]["freshness"]).to include("as_of", "replica_lag_seconds")
      expect(AdminMcpAuditLog.last).to have_attributes(
        user: admin,
        api_token: token,
        tool_name: "sql",
        row_count: 1,
        status: "ok"
      )

      json_res = call_tool("sql", { query: "SELECT 42 AS answer, true AS ok", format: "json" })["structuredContent"]
      expect(json_res["data"]).to eq([{ "answer" => 42, "ok" => true }])

      ndjson_res = call_tool("sql", { query: "SELECT generate_series(1, 2) AS n", format: "ndjson" })["structuredContent"]
      expect(ndjson_res["data"]).to eq("{\"n\":1}\n{\"n\":2}\n")
    end

    it "strips excluded credential columns even on SELECT * and row_to_json" do
      event = create(:event)
      donation_id = Donation.insert!(
        {
          event_id: event.id,
          name: "Donor",
          email: "donor@example.com",
          amount: 500,
          aasm_state: "pending",
          stripe_client_secret: "pi_secret_should_never_leak",
          created_at: Time.current,
          updated_at: Time.current
        },
        returning: :id
      ).rows.first.first

      star = call_tool("sql", { query: "SELECT * FROM donations WHERE id = #{donation_id}", format: "json" })
      expect(star["isError"]).to be_falsey
      expect(star["structuredContent"]["columns"]).not_to include("stripe_client_secret")
      expect(star["structuredContent"]["data"].to_json).not_to include("pi_secret_should_never_leak")

      row_json = call_tool("sql", { query: "SELECT row_to_json(donations) AS payload FROM donations WHERE id = #{donation_id}", format: "json" })
      expect(row_json["isError"]).to be_falsey
      expect(row_json["structuredContent"]["data"].to_json).not_to include("pi_secret_should_never_leak")

      explicit = call_tool("sql", { query: "SELECT stripe_client_secret FROM donations WHERE id = #{donation_id}" })
      expect(explicit["isError"]).to be(true)
      expect(explicit.dig("content", 0, "text")).to include("restricted")
    end

    it "cursor-paginates by row limit and byte cap, and rejects tampered or foreign cursors" do
      query = "SELECT generate_series(1, 5) AS n"
      page1 = call_tool("sql", { query:, limit: 2, format: "json" })["structuredContent"]
      expect(page1).to include("row_count" => 2, "has_more" => true, "data" => [{ "n" => 1 }, { "n" => 2 }])
      expect(page1["next_cursor"]).to be_present

      page2 = call_tool("sql", { query:, cursor: page1["next_cursor"] })["structuredContent"]
      expect(page2).to include("row_count" => 2, "has_more" => true, "data" => [{ "n" => 3 }, { "n" => 4 }])

      page3 = call_tool("sql", { query:, cursor: page2["next_cursor"] })["structuredContent"]
      expect(page3).to include("row_count" => 1, "has_more" => false, "data" => [{ "n" => 5 }])
      expect(page3["next_cursor"]).to be_nil

      # Cursor cannot be reused by a different user or different query
      other_token = create(:api_token, user: auditor, application: admin_app, scopes: AdminMcpController::READ_SCOPE)
      foreign = call_tool("sql", { query:, cursor: page1["next_cursor"] }, tok: other_token)
      expect(foreign["isError"]).to be(true)
      expect(foreign.dig("content", 0, "text")).to include("does not match")

      wrong_query = call_tool("sql", { query: "SELECT generate_series(1, 6) AS n", cursor: page1["next_cursor"] })
      expect(wrong_query["isError"]).to be(true)

      # Byte-cap pagination
      stub_const("AdminMcpService::Sql::Runner::MAX_RESPONSE_BYTES", 60)
      capped = call_tool("sql", { query: "SELECT repeat('a', 30) AS pad, generate_series(1, 4) AS n", limit: 10 })["structuredContent"]
      expect(capped["truncated_by_bytes"]).to be(true)
      expect(capped["has_more"]).to be(true)
      expect(capped["next_cursor"]).to be_present
      expect(capped["row_count"]).to be < 4
    end

    it "returns DidYouMean hints on bad column and table names" do
      bad_col = call_tool("sql", { query: "SELECT ful_name FROM users LIMIT 1" })
      expect(bad_col["isError"]).to be(true)
      expect(bad_col.dig("content", 0, "text")).to include("full_name")

      bad_table = call_tool("sql", { query: "SELECT id FROM evnts LIMIT 1" })
      expect(bad_table["isError"]).to be(true)
      expect(bad_table.dig("content", 0, "text")).to include("events")
    end

    it "enforces PostgreSQL read-only transactions and extended-protocol single-statement execution" do
      AdminMcpService::Sql::Connection.with_read_only_connection do |conn|
        expect { conn.exec_params("INSERT INTO tags (label, created_at, updated_at) VALUES ($1, NOW(), NOW())", ["nope"]) }
          .to raise_error(PG::ReadOnlySqlTransaction)

        expect { conn.exec_params("SELECT 1; SELECT 2", []) }
          .to raise_error(PG::SyntaxError, /multiple commands/)
      end
    end

    it "fails closed outside test when neither ADMIN_MCP_DATABASE_URL nor BLAZER_DATABASE_URL is configured" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(Rails.env).to receive(:test?).and_return(false)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("ADMIN_MCP_DATABASE_URL").and_return(nil)
      allow(ENV).to receive(:[]).with("BLAZER_DATABASE_URL").and_return(nil)

      res = call_tool("sql", { query: "SELECT 1" })
      expect(res["isError"]).to be(true)
      expect(res.dig("content", 0, "text")).to include("ADMIN_MCP_DATABASE_URL")
    end

    it "enforces fail-closed rate limiting and acquires concurrency slots before burning rate-limit quota" do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)
      stub_const("AdminMcpService::Sql::Runner::QUERIES_PER_MINUTE", 1)

      # Busy rejection must NOT consume the rate-limit slot
      taken = AdminMcpService::Sql::Runner::SLOTS.drain_permits
      begin
        busy = call_tool("sql", { query: "SELECT 1" })
        expect(busy["isError"]).to be(true)
        expect(busy.dig("content", 0, "text")).to include("busy")
      ensure
        AdminMcpService::Sql::Runner::SLOTS.release(taken)
      end

      # First actual query succeeds; second hits rate limit
      expect(call_tool("sql", { query: "SELECT 1" })["isError"]).to be_falsey
      limited = call_tool("sql", { query: "SELECT 1" })
      expect(limited["isError"]).to be(true)
      expect(limited.dig("content", 0, "text")).to include("too quickly")

      # Redis / cache outage fails closed instead of allowing unlimited queries
      allow(cache).to receive(:increment).and_return(nil)
      unavailable = call_tool("sql", { query: "SELECT 1" })
      expect(unavailable["isError"]).to be(true)
      expect(unavailable.dig("content", 0, "text")).to include("rate limiter is temporarily unavailable")
    end
  end
end
