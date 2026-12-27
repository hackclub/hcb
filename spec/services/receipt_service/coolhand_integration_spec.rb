# frozen_string_literal: true

require "rails_helper"

# The wiring end to end, with the real Squishling adapter (RubyLLM), Coolhand outer-loop agent and Coolhand client, and only the HTTP
# endpoints stubbed: the model request carries a call id we chose, Coolhand logs it under that id, and the
# comparison with the Ruby matcher is sent as feedback on the same request.
RSpec.describe "Receipt matching with Coolhand" do
  let_it_be(:user) { create(:user) }
  let(:coolhand_logs) { [] }
  let(:coolhand_feedback) { [] }

  # Made for every example either way; each example's receipts roll back.
  let_it_be(:ledger_item) { create_card_charge(user:) }
  let(:receipt) do
    receipt = create_bin_receipt(user:)
    receipt.update!(extracted_total_amount_cents: 12_34, extracted_card_last4: ledger_item.linked_object.stripe_card.last4, extracted_date: ledger_item.datetime.to_date,
                    extracted_merchant_name: "merchant 1", data_extracted: true)
    receipt
  end

  def run_match(ruby_result: nil)
    match = ReceiptService::Match.new(receipt:, extracted: receipt, candidates: [ReceiptService::Match.candidate(ledger_item)], ruby_result:)
    match.shadow!
  end

  # RubyLLM talks to OpenAI's Responses API for this model.
  def model_reply(ledger_item_id)
    answer = { ledger_item_id:, confidence: 0.9, rationale: nil }.to_json
    message = { type: "message", role: "assistant", status: "completed", content: [{ type: "output_text", text: answer }] }

    { id: "resp_1", object: "response", status: "completed", model: "gpt-5.6-terra-2026-07-09", output: [message],
      usage: { input_tokens: 100, output_tokens: 10, total_tokens: 110 }
}.to_json
  end

  before do
    allow(Credentials).to receive(:fetch).and_call_original
    allow(Credentials).to receive(:fetch).with(:OPENAI, :RECEIPT_EXTRACTION).and_return("sk-test")
    @adapter_before = Squishling.config.adapter
    @override_before = Squishling.config.adapter_override
    @outer_loop_agent_before = Squishling.config.outer_loop_agent
    @ruby_llm_key_before = RubyLLM.config.openai_api_key
    @coolhand_before = %i[api_key enabled silent].index_with { |name| Coolhand.configuration.public_send(name) }
    RubyLLM.configure { |config| config.openai_api_key = "sk-test" }

    Coolhand.configure do |config|
      config.api_key = "coolhand-test"
      config.enabled = true
      config.silent = true
    end
    Squishling.configure do |config|
      config.adapter = :ruby_llm
      config.outer_loop_agent = ReceiptMatchingCoolhandAgent.new
      config.adapter_override = nil # the suite-wide guard (spec/support/squishling_support.rb) outranks config.adapter
    end

    stub_request(:post, /coolhandlabs.com\/api\/v2\/llm_request_logs\z/).to_return do |request|
      coolhand_logs << JSON.parse(request.body)
      { status: 200, body: { id: 1 }.to_json }
    end
    stub_request(:post, /coolhandlabs.com\/api\/v2\/llm_request_log_feedbacks\z/).to_return do |request|
      coolhand_feedback << JSON.parse(request.body)
      { status: 200, body: { id: 2 }.to_json }
    end
  end

  it "records a Ruby pick outside the offered charges without sending comparison feedback" do
    stub_request(:post, "https://api.openai.com/v1/responses").to_return(status: 200, body: model_reply(nil), headers: { "Content-Type" => "application/json" })
    older_charge = create(:ledger_item)

    run_match(ruby_result: ReceiptService::Match.result_for(older_charge.public_id, 5))
    Coolhand.flush

    run = match_runs.sole.properties
    expect(run).to include("ruby_ledger_item_id" => older_charge.public_id, "ruby_pick_offered" => false,
                           "offered_ledger_item_ids" => [ledger_item.public_id], "agreed" => nil)
    expect(coolhand_logs.size).to eq(1)
    expect(coolhand_feedback).to be_empty
  end

  after do
    Coolhand.flush
    Coolhand::NetHttpInterceptor.unpatch!
    Coolhand.configure do |config|
      @coolhand_before.each { |name, value| config.public_send(:"#{name}=", value) }
    end
    RubyLLM.configure { |config| config.openai_api_key = @ruby_llm_key_before }
    Squishling.configure do |config|
      config.outer_loop_agent = @outer_loop_agent_before
      config.adapter = @adapter_before
      config.adapter_override = @override_before
    end
  end

  it "tags the model request with the run's call id and sends the comparison as feedback on it" do
    stub_request(:post, "https://api.openai.com/v1/responses").to_return(status: 200, body: model_reply(nil), headers: { "Content-Type" => "application/json" })

    run_match
    Coolhand.flush

    run = match_runs.sole.properties
    expect(run["request_id"]).to eq("#{run['call_id']}.1")

    log = coolhand_logs.sole.fetch("llm_request_log")
    expect(log["client_unique_id"]).to eq(run["request_id"])
    expect(log.dig("declared", "workload", "key")).to eq("ReceiptService::Match#call")

    feedback = coolhand_feedback.sole.fetch("llm_request_log_feedback")
    expect(feedback).to include("client_unique_id" => run["request_id"], "sentiment" => "dislike")
    expect(JSON.parse(feedback["revised_output"])).to include("ledger_item_id" => ledger_item.public_id) # the Ruby matcher's pick
  end

  it "captures the shadow run after reversal without sending comparison feedback" do
    stub_request(:post, "https://api.openai.com/v1/responses").to_return(status: 200, body: model_reply(nil), headers: { "Content-Type" => "application/json" })
    ReceiptService::MatchLog.record!(receipt:, kind: "reversed", ledger_item:)

    run_match
    Coolhand.flush

    expect(match_runs.sole.properties).to include("agreed" => false)
    expect(coolhand_logs.size).to eq(1)
    expect(coolhand_feedback).to be_empty
  end

  it "does not capture unrelated requests to the same provider endpoint" do
    url = "https://api.openai.com/v1/responses"
    stub_request(:post, url).to_return(status: 200, body: model_reply(nil), headers: { "Content-Type" => "application/json" })

    Net::HTTP.post(URI(url), { model: "gpt-4.1" }.to_json, "Content-Type" => "application/json")
    Coolhand.flush

    expect(coolhand_logs).to be_empty
  end

  it "exports validation feedback only before reversal, while still capturing rejected requests afterward" do
    stub_request(:post, "https://api.openai.com/v1/responses")
      .to_return(status: 200, body: model_reply("unoffered"), headers: { "Content-Type" => "application/json" })

    run_match
    Coolhand.flush
    expect(ReceiptMatchingCoolhandAgent.drain(timeout: 5)).to be(true)
    expect(coolhand_feedback).not_to be_empty
    expect(coolhand_feedback.first.fetch("llm_request_log_feedback")["explanation"]).to include("ledger_item_id must identify an offered candidate")
    logged_requests = coolhand_logs.size
    feedback_count = coolhand_feedback.size

    ReceiptService::MatchLog.record!(receipt:, kind: "reversed", ledger_item:)
    run_match
    Coolhand.flush
    expect(ReceiptMatchingCoolhandAgent.drain(timeout: 5)).to be(true)

    expect(coolhand_logs.size).to be > logged_requests
    expect(coolhand_feedback.size).to eq(feedback_count)
  end

  it "only captures baseline OCR when the receipt owner is in the cohort" do
    completion = { choices: [{ message: { content: { transaction_memo: "Stickers" }.to_json } }] }.to_json
    stub_request(:post, "https://api.openai.com/v1/chat/completions")
      .to_return(status: 200, body: completion, headers: { "Content-Type" => "application/json" })

    expect(ReceiptService::Extract.features(receipt, "test OCR")).to include("transaction_memo" => "Stickers")
    Coolhand.flush
    expect(coolhand_logs).to be_empty

    Flipper.enable_actor(:receipt_matching_shadow, user)
    expect(ReceiptService::Extract.features(receipt, "test OCR")).to include("transaction_memo" => "Stickers")
    Coolhand.flush
    expect(coolhand_logs.sole.fetch("llm_request_log")).to include("client_unique_id" => ReceiptService::Extract.client_id(receipt))
  end
end
