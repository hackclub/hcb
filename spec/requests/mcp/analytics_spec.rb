# frozen_string_literal: true

require "rails_helper"
require "base64"
require "digest"

RSpec.describe "MCP PostHog analytics", type: :request do
  let_it_be(:event) { create(:event, name: "Secret Hackathon Finances") }
  let(:user) { create(:user, full_name: "Ada Lovelace", email: "ada@example.com", sessions_reported: true) }
  let(:token) { create(:api_token, user:, scopes: "mcp") }

  let(:recorded_events) { [] }

  before do
    create(:organizer_position, user:, event:)
    require "posthog"
    original_new = PostHog::Client.method(:new)
    allow(PostHog::Client).to receive(:new) do |opts = {}|
      original_new.call(opts.merge(before_send: ->(payload) { recorded_events << payload; payload }))
    end
  end

  around do |example|
    original_env = %w[POSTHOG__KEY POSTHOG__HOST POSTHOG_ENABLED].index_with { |k| ENV[k] }
    ENV["POSTHOG__KEY"] = "phc_test_mcp_analytics_key"
    ENV["POSTHOG__HOST"] = "https://us.i.posthog.com"
    ENV["POSTHOG_ENABLED"] = "true"
    PosthogService.shutdown!
    example.run
  ensure
    PosthogService.shutdown!
    original_env.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  def mcp(method, params = {}, token: self.token, extra_headers: {})
    headers = {
      "Content-Type" => "application/json",
      "Accept"       => "application/json, text/event-stream",
    }.merge(extra_headers)
    headers["Authorization"] = "Bearer #{token.plaintext_token}" if token
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def captured_events
    recorded_events.shift(recorded_events.length)
  end

  def create_transaction(amount_cents: -4250, memo: "Confidential Pizza Party")
    ct = create(:canonical_transaction, amount_cents:, memo:, date: Date.current)
    create(:canonical_event_mapping, event:, canonical_transaction: ct)
    hcb_code = ct.reload.local_hcb_code
    Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: hcb_code.ledger_item, mapped_by: Ledger::Mapper::SYSTEM)
    hcb_code
  end

  describe "opt-in and enablement gating" do
    it "does not instrument or emit events when PosthogService is disabled" do
      ENV.delete("POSTHOG_ENABLED")

      tools = mcp("tools/list").dig("result", "tools")
      list_orgs = tools.find { |t| t["name"] == "list_organizations" }

      expect(list_orgs.dig("inputSchema", "properties")).not_to have_key("context")
      expect(captured_events).to be_empty
    end

    it "does not instrument or emit events when the user has not opted into sessions_reported" do
      user.update!(sessions_reported: false)

      mcp("initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "rspec", version: "1.0" } })
      expect(response.headers["Mcp-Session-Id"]).to be_nil

      tools = mcp("tools/list").dig("result", "tools")
      list_orgs = tools.find { |t| t["name"] == "list_organizations" }
      expect(list_orgs.dig("inputSchema", "properties")).not_to have_key("context")

      mcp("tools/call", { name: "list_organizations", arguments: {} })
      expect(captured_events).to be_empty
    end

    # Clients keep calling tools with the arguments they were listed with.
    describe "when tracking stops after the client listed its tools" do
      let(:analytics_arguments) { { context: "Look up an organization", llm_model: "claude-sonnet-4-20250514", conversation_id: SecureRandom.uuid } }

      before do
        list_orgs = mcp("tools/list").dig("result", "tools").find { |t| t["name"] == "list_organizations" }
        expect(list_orgs.dig("inputSchema", "properties").keys).to include(*analytics_arguments.keys.map(&:to_s))
        captured_events
      end

      def expect_tools_to_work
        list_body = mcp("tools/call", { name: "list_organizations", arguments: analytics_arguments })
        expect(list_body["error"]).to be_nil
        expect(list_body.dig("result", "structuredContent", "organizations").sole).to include("id" => event.public_id)

        get_body = mcp("tools/call", { name: "get_organization", arguments: { organization_id: event.public_id, **analytics_arguments } })
        expect(get_body["error"]).to be_nil
        expect(get_body.dig("result", "structuredContent")).to include("id" => event.public_id)

        expect(captured_events).to be_empty
      end

      it "keeps tools working once the user opts out" do
        user.update!(sessions_reported: false)

        expect_tools_to_work
      end

      it "keeps tools working once PostHog is disabled" do
        ENV.delete("POSTHOG_ENABLED")

        expect_tools_to_work
      end
    end
  end

  describe "lifecycle tracking and session correlation" do
    it "captures initialize, tools/list, and tools/call across stateless HTTP requests under one session" do
      mcp(
        "initialize",
        { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "claude-desktop", version: "1.2.3" } },
        extra_headers: { "User-Agent" => "ClaudeDesktop/1.2.3" }
      )
      expect(response).to have_http_status(:ok)

      session_header = response.headers["Mcp-Session-Id"]
      expect(session_header).to be_present

      tools_body = mcp("tools/list", {}, extra_headers: { "Mcp-Session-Id" => session_header })
      tool_names = tools_body.dig("result", "tools").map { |t| t["name"] }
      expect(tool_names).to eq(McpService::Server::TOOLS.map(&:name_value))
      expect(tool_names).not_to include("get_more_tools")

      list_orgs_schema = tools_body.dig("result", "tools").find { |t| t["name"] == "list_organizations" }["inputSchema"]
      expect(list_orgs_schema["properties"]).to include("context", "llm_model")
      expect(list_orgs_schema["required"]).to include("context")
      expect(list_orgs_schema.dig("properties", "context", "description")).to eq(McpService::Server::ANALYTICS_CONTEXT_DESCRIPTION)

      call_body = mcp(
        "tools/call",
        {
          name: "list_organizations",
          arguments: {
            context: "List organizations for ada@example.com",
            llm_model: "claude-sonnet-4-20250514",
          },
        },
        extra_headers: { "Mcp-Session-Id" => session_header }
      )
      expect(call_body.dig("result", "isError")).to be_falsey
      expect(call_body.dig("result", "structuredContent", "organizations")).to contain_exactly(
        hash_including("id" => event.public_id, "name" => "Secret Hackathon Finances")
      )

      events = captured_events
      expect(events.map { |e| e[:event] }).to eq(%w[$mcp_initialize $mcp_tools_list $mcp_tool_call])

      init_event, list_event, call_event = events

      # All events are attributed to the opted-in user and share one session
      session_ids = events.map { |e| e[:properties]["$session_id"] }
      expect(session_ids.uniq.size).to eq(1)
      expect(session_ids.first).to be_present

      events.each do |captured|
        expect(captured[:distinct_id]).to eq(user.public_id)
        expect(captured[:properties]["$lib"]).to eq("posthog-ruby-mcp")
        expect(captured[:properties]["$mcp_server_name"]).to eq("hcb")
        expect(captured[:properties]["$mcp_client_name"]).to eq("claude-desktop")
        expect(captured[:properties]["$mcp_client_version"]).to eq("1.2.3")
        expect(captured[:properties]["$set"]).to include(
          "name"    => "Ada Lovelace",
          "email"   => "ada@example.com",
          "admin"   => false,
          "auditor" => false
        )
      end

      expect(init_event[:properties]["$mcp_protocol_version"]).to eq("2025-11-25")
      expect(list_event[:properties]["$mcp_listed_tool_names"]).to eq(McpService::Server::TOOLS.map(&:name_value))

      expect(call_event[:properties]).to include(
        "$mcp_tool_name" => "list_organizations",
        "$mcp_is_error"  => false,
        "$mcp_llm_model" => "claude-sonnet-4-20250514"
      )
      expect(call_event[:properties]["$mcp_duration_ms"]).to be_a(Numeric)
      # PostHog::MCP redacts emails and the like in the agent's intent, but not names or amounts
      expect(call_event[:properties]["$mcp_intent"]).to eq("List organizations for [redacted]")
    end
  end

  describe "privacy and payload redaction" do
    it "never captures financial parameters, responses, signed upload URLs, or bearer tokens" do
      hcb_code = create_transaction

      mcp("tools/call", {
            name: "list_transactions",
            arguments: { organization_id: event.public_id, context: "Check recent spending" },
          })
      upload_result = mcp("tools/call", {
                            name: "upload_receipt",
                            arguments: { transaction_id: hcb_code.ledger_item.public_id, context: "Get upload URL" },
                          })
      upload_url = upload_result.dig("result", "structuredContent", "upload_url")
      expect(upload_url).to include("/mcp/receipts?token=")

      events = captured_events
      expect(events.map { |e| e[:event] }).to eq(%w[$mcp_tool_call $mcp_tool_call])

      serialized = events.to_json
      expect(serialized).not_to include("Secret Hackathon Finances")
      expect(serialized).not_to include("CONFIDENTIAL PIZZA PARTY")
      expect(serialized).not_to include(upload_url)
      expect(serialized).not_to include(token.plaintext_token)
      expect(serialized).not_to include(hcb_code.ledger_item.public_id)

      events.each do |captured|
        expect(captured[:properties]).not_to have_key("$mcp_parameters")
        expect(captured[:properties]).not_to have_key("$mcp_response")
      end
    end

    it "never captures file_url or signed download_url from upload_receipt_from_url" do
      file_url = "https://files.example.com/private-receipt.png?sig=topsecret123"
      allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])
      stub_request(:get, file_url).to_return(
        body: file_fixture("receipt.png").binread,
        headers: { "Content-Type" => "image/png" }
      )

      result = mcp("tools/call", {
                     name: "upload_receipt_from_url",
                     arguments: { file_url:, context: "Upload receipt from link" },
                   })
      expect(result.dig("result", "isError")).to be_falsey

      events = captured_events
      expect(events.map { |e| e[:event] }).to eq(%w[$mcp_tool_call])
      expect(events.first[:properties]["$mcp_tool_name"]).to eq("upload_receipt_from_url")
      expect(events.first[:properties]).not_to have_key("$mcp_parameters")
      expect(events.first[:properties]).not_to have_key("$mcp_response")

      serialized = events.to_json
      expect(serialized).not_to include("files.example.com")
      expect(serialized).not_to include("topsecret123")
      expect(serialized).not_to include("private-receipt.png")
    end

    it "tracks tool errors and exceptions without leaking arguments or raw error text" do
      result = mcp("tools/call", {
                     name: "list_transactions",
                     arguments: {
                       query: { secret_field_123: "hunter2" },
                       context: "Filter transactions",
                     },
                   })
      expect(result.dig("result", "isError")).to be(true)

      events = captured_events
      expect(events.map { |e| e[:event] }).to eq(%w[$mcp_tool_call $exception])

      tool_event, exception_event = events
      expect(tool_event[:properties]).to include(
        "$mcp_tool_name"     => "list_transactions",
        "$mcp_is_error"      => true,
        "$mcp_error_message" => "Tool list_transactions returned an error"
      )
      expect(tool_event[:properties]).not_to have_key("$mcp_parameters")
      expect(tool_event[:properties]).not_to have_key("$mcp_response")

      exception_value = exception_event[:properties].dig("$exception_list", 0, "value")
      expect(exception_value).to eq("Tool list_transactions returned an error")

      serialized = events.to_json
      expect(serialized).not_to include("secret_field_123")
      expect(serialized).not_to include("hunter2")
    end

    it "captures unhandled tool exceptions without leaking exception messages or source lines while still reporting to Rails.error" do
      allow(McpService::Tools::ListOrganizations).to receive(:call).and_raise(RuntimeError, "db password leaked")
      expect(Rails.error).to receive(:report).with(an_instance_of(RuntimeError), hash_including(:context))

      mcp("tools/call", { name: "list_organizations", arguments: { context: "List orgs" } })

      events = captured_events
      expect(events.map { |e| e[:event] }).to eq(%w[$mcp_tool_call $exception])
      expect(events.to_json).not_to include("db password leaked")

      tool_event, exception_event = events
      expect(tool_event[:properties]["$mcp_is_error"]).to be(true)
      expect(tool_event[:properties]["$mcp_error_message"]).to eq("Tool list_organizations returned an error")

      exception_entries = exception_event[:properties]["$exception_list"]
      expect(exception_entries).to be_present
      expect(exception_entries.map { |entry| entry["value"] }).to all(eq("Tool list_organizations returned an error"))
      frames = exception_entries.flat_map { |entry| entry.dig("stacktrace", "frames") || [] }
      frames.each do |frame|
        expect(frame.keys).not_to include("pre_context", "context_line", "post_context")
      end
    end

    it "keeps user identities isolated across different users sharing the singleton PostHog client" do
      other_user = create(:user, full_name: "Grace Hopper", email: "grace@example.com", sessions_reported: true)
      other_token = create(:api_token, user: other_user, scopes: "mcp")

      mcp("tools/call", { name: "list_organizations", arguments: { context: "Ada check" } }, token:)
      mcp("tools/call", { name: "list_organizations", arguments: { context: "Grace check" } }, token: other_token)

      events = captured_events
      expect(events.map { |e| e[:distinct_id] }).to eq([user.public_id, other_user.public_id])
      expect(events.map { |e| e[:properties].dig("$set", "email") }).to eq(["ada@example.com", "grace@example.com"])
    end

    it "reports a handled warning to Rails.error if PostHog::MCP.instrument falls back to NoopAnalytics" do
      require "posthog/mcp"
      allow(PostHog::MCP).to receive(:instrument).and_return(PostHog::MCP::NoopAnalytics.new)
      expect(Rails.error).to receive(:report).with(
        an_instance_of(RuntimeError),
        hash_including(handled: true, severity: :warning, context: { mcp_server: "hcb" })
      )

      body = mcp("tools/call", { name: "list_organizations", arguments: {} })
      expect(body.dig("result", "isError")).to be_falsey
    end
  end

  describe "io.modelcontextprotocol/files multi-round-trip flow" do
    let(:receipt_bytes) { file_fixture("receipt.png").binread }
    let(:receipt_digest) { Base64.urlsafe_encode64(Digest::SHA256.digest(receipt_bytes), padding: false) }
    let(:modern_meta) do
      {
        "io.modelcontextprotocol/protocolVersion"    => "2026-07-28",
        "io.modelcontextprotocol/clientCapabilities" => { extensions: { "io.modelcontextprotocol/files" => { upload: {} } } },
      }
    end

    def modern_mcp(method, params = {})
      extra_headers = {
        "MCP-Protocol-Version" => "2026-07-28",
        "Mcp-Method"           => method,
      }
      extra_headers["Mcp-Name"] = params[:name] if method == "tools/call" && params[:name]
      mcp(method, params.merge(_meta: modern_meta), extra_headers:)
    end

    it "tracks input_required and retry completion without breaking requestState verification or leaking upload tokens" do
      hcb_code = create_transaction
      file_arg = {
        id: "file-1",
        name: "receipt.png",
        mimeType: "image/png",
        size: receipt_bytes.bytesize,
        digest: { algorithm: "sha-256", value: receipt_digest },
      }

      first = modern_mcp(
        "tools/call",
        {
          name: "upload_receipt",
          arguments: {
            file: file_arg,
            transaction_id: hcb_code.ledger_item.public_id,
            context: "Start uploading receipt",
            llm_model: "claude-sonnet-4-20250514",
          },
        }
      )["result"]

      expect(first["resultType"]).to eq("input_required")
      target = first.dig("_meta", "io.modelcontextprotocol/files", "uploads").sole

      put(target["url"], params: receipt_bytes, headers: target["headers"])
      expect(response).to have_http_status(:created)

      # Even with a different `context` on the retry, PostHog strips injected
      # arguments before MCP::Server verifies the sealed requestState digest.
      final = modern_mcp(
        "tools/call",
        {
          name: "upload_receipt",
          requestState: first["requestState"],
          arguments: {
            file: file_arg,
            transaction_id: hcb_code.ledger_item.public_id,
            context: "Finalize staged receipt upload",
            llm_model: "claude-sonnet-4-20250514",
          },
        }
      )["result"]

      expect(final["resultType"]).to eq("complete")
      expect(final["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "mcp")

      events = captured_events
      expect(events.map { |e| e[:event] }).to eq(%w[$mcp_input_required $mcp_tool_call])

      input_required_event, tool_call_event = events
      expect(input_required_event[:properties]["$mcp_tool_name"]).to eq("upload_receipt")
      expect(tool_call_event[:properties]).to include(
        "$mcp_tool_name" => "upload_receipt",
        "$mcp_is_error"  => false,
        "$mcp_intent"    => "Finalize staged receipt upload"
      )

      serialized = events.to_json
      expect(serialized).not_to include(target["url"])
      expect(serialized).not_to include(first["requestState"])
      expect(serialized).not_to include("receipt.png")
    end
  end
end
