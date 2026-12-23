# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptService::Extract do
  def build_receipt(**attributes)
    user = create(:user)
    Receipt.new(upload_method: :api, user:, textual_content: "some receipt text", **attributes).tap do |receipt|
      receipt.file.attach(
        io: StringIO.new(File.binread(Rails.root.join("spec/fixtures/files/receipt.png"))),
        filename: "receipt.png",
        content_type: "image/png"
      )
      receipt.save!
    end
  end

  let(:extracted_data) do
    {
      transaction_memo: "☕ Coffee from Cafe",
      total_amount_cents: 500,
      currency: "usd",
      invoice_number: "INV-0042"
    }
  end

  let(:ai_response_body) do
    {
      choices: [
        {
          message: {
            content: extracted_data.to_json
          }
        }
      ]
    }.to_json
  end

  before do
    allow(Credentials).to receive(:fetch).and_call_original
    allow(Credentials).to receive(:fetch).with(:OPENAI, :RECEIPT_EXTRACTION).and_return("sk-test")

    stub_request(:post, "https://api.openai.com/v1/chat/completions")
      .to_return(status: 200, body: ai_response_body, headers: { "Content-Type" => "application/json" })
  end

  it "persists the extracted data onto the receipt" do
    receipt = build_receipt

    described_class.new(receipt:).run!

    receipt.reload
    expect(receipt.data_extracted?).to be(true)
    expect(receipt.suggested_memo).to eq("☕ Coffee from Cafe")
    expect(receipt.extracted_invoice_number).to eq("INV-0042")
  end

  it "does not send blank OCR text to the extraction model" do
    receipt = build_receipt(textual_content: "")

    described_class.new(receipt:).run!

    expect(receipt.reload.data_extracted?).to be(true)
    expect(a_request(:post, "https://api.openai.com/v1/chat/completions")).not_to have_been_made
  end

  # The baseline is what the squished matcher is measured against, so the request it makes must not drift.
  describe "the baseline's request to OpenAI" do
    let(:original_prompt) do
      <<~PROMPT
        You are a helpful assistant that extracts important features from receipts. You must extract the following features in JSON format:

        subtotal_amount_cents
        total_amount_cents // the amount likely to be charged to a credit card
        currency // 3-digit ISO 4217 currency code
        card_last_four
        date // in the format of YYYY-MM-DD
        merchant_url // URL for merchant's primary website including https, if available
        merchant_name // short recognizable concise common name without identifiers or order numbers
        merchant_zip_code // if available
        invoice_number // the invoice number as printed on the receipt, if available
        transaction_memo // a good memo includes quantity (if it's more than one), the item(s) purchased, and the merchant. pretend someone will use the memos in the sentence, "In this transaction, I purchased (a) <memo>" where <memo> is what you generate. some good examples are "🏷️ 5,000 Event stickers from StickerMule", "💧 Office water supply from Culligan", "🔌 USB-C cable for MacBook", "💾 10 Airtable team seats for December", and "🚕 Uber to SFO Airport". avoid generic quantifiers like "multiple", "many", or "assorted", using improper capitalization, unnecessarily verbose descriptions, addresses, and transaction/merchant/order IDs. Ensure memos are less than 60 characters.

        If you can't extract a feature, or if you can't find any features, return null for the respective keys.
      PROMPT
    end

    it "uses the original prompt, model and shape (chat completions, a system message and the receipt's text)" do
      receipt = build_receipt(textual_content: "some receipt text")
      request = nil
      stub_request(:post, "https://api.openai.com/v1/chat/completions").to_return do |req|
        request = req
        { status: 200, body: ai_response_body, headers: { "Content-Type" => "application/json" } }
      end

      described_class.new(receipt:).run!

      expect(ReceiptService::Extract::PROMPT).to eq(original_prompt)
      body = JSON.parse(request.body)
      expect(body.except("stream")).to eq(
        "model"    => "gpt-5.6-luna",
        "messages" => [{ "role" => "system", "content" => original_prompt }, { "role" => "user", "content" => "some receipt text" }]
      )
      expect(body["stream"]).to be(false) # OpenAI's default
      expect(request.headers["Authorization"]).to eq("Bearer sk-test")
    end

    it "truncates a long receipt the way it always has" do
      text = "a" * 90_000
      receipt = build_receipt(textual_content: text)
      sent = nil
      stub_request(:post, "https://api.openai.com/v1/chat/completions").to_return do |req|
        sent = JSON.parse(req.body).dig("messages", 1, "content")
        { status: 200, body: ai_response_body, headers: { "Content-Type" => "application/json" } }
      end

      described_class.new(receipt:).run!

      expect(sent).to eq(text.truncate(80_000, omission: "...#{text.last(40_000)}"))
    end

    it "makes one attempt, with no retries" do
      receipt = build_receipt
      stub = stub_request(:post, "https://api.openai.com/v1/chat/completions").to_return(status: 500, body: { error: { message: "boom" } }.to_json, headers: { "Content-Type" => "application/json" })

      expect { described_class.new(receipt:).run! }.to raise_error(RubyLLM::Error)
      expect(stub).to have_been_requested.once
    end

    it "leaves the receipt to be read again when the answer isn't JSON" do
      receipt = build_receipt
      stub_request(:post, "https://api.openai.com/v1/chat/completions")
        .to_return(status: 200, body: { choices: [{ message: { content: "Sorry, no." } }] }.to_json, headers: { "Content-Type" => "application/json" })

      expect(described_class.new(receipt:).run!).to be_nil
      expect(receipt.reload.data_extracted?).to be(false)
    end

    it "reads fenced JSON, and an array holding the receipt's features" do
      receipt = build_receipt
      stub_request(:post, "https://api.openai.com/v1/chat/completions")
        .to_return(status: 200, body: { choices: [{ message: { content: "```json\n[#{extracted_data.to_json}]\n```" } }] }.to_json, headers: { "Content-Type" => "application/json" })

      described_class.new(receipt:).run!

      expect(receipt.reload.suggested_memo).to eq("☕ Coffee from Cafe")
    end

    it "names the request after the receipt in Coolhand, so feedback on the suggested memo can find it" do
      receipt = build_receipt
      Flipper.enable_actor(:receipt_matching_shadow, receipt.user)
      declared = nil
      allow(Coolhand).to receive(:with_context).and_wrap_original do |original, **options, &block|
        declared = options
        original.call(**options, &block)
      end

      described_class.new(receipt:).run!

      expect(declared).to include(reporter: "hcb", client_unique_id: "receipt-extract:#{receipt.id}",
                                  workload: a_hash_including(key: "ReceiptService::Extract.features"))
    end
  end

  describe "the AI memo suggestion" do
    let(:item_target) { ActionView::RecordIdentifier.dom_id(ledger_item, :ai_memo) }

    context "on a receipt attached to a ledger item with an HCB code" do
      let_it_be(:ledger_item) { create(:ledger_item) }

      before { create(:hcb_code, ledger_item:) }

      it "broadcasts to both headings over the item's stream" do
        receipt = build_receipt(receiptable: ledger_item)

        expect(Turbo::StreamsChannel).to receive(:broadcast_action_later_to)
          .with([ledger_item, "ai_memo"], hash_including(target: item_target, partial: "ledger/items/memo/ai"))
        expect(Turbo::StreamsChannel).to receive(:broadcast_action_later_to)
          .with([ledger_item, "ai_memo"], hash_including(target: "ai_memo", partial: "hcb_codes/memo/ai"))

        described_class.new(receipt:).run!
      end

      # Broadcasting through the HcbCode model made Turbo add an `hcb_code`
      # local, which the ledger item partial's strict `(item:)` locals
      # rejected, so the broadcast job raised ActionView::Template::Error.
      it "renders both partials without error" do
        receipt = build_receipt(receiptable: ledger_item)

        expect {
          perform_enqueued_jobs(only: Turbo::Streams::ActionBroadcastJob) do
            described_class.new(receipt:).run!
          end
        }.not_to raise_error
      end
    end

    context "on a receipt attached to a ledger item with no HCB code" do
      let_it_be(:ledger_item) { create(:ledger_item) }

      it "broadcasts to the item's heading only" do
        receipt = build_receipt(receiptable: ledger_item)

        expect(Turbo::StreamsChannel).to receive(:broadcast_action_later_to)
          .with([ledger_item, "ai_memo"], hash_including(target: item_target)).once

        described_class.new(receipt:).run!
      end
    end

    it "is not broadcast for a receipt that isn't on a ledger item" do
      receipt = build_receipt

      expect(Turbo::StreamsChannel).not_to receive(:broadcast_action_later_to)

      described_class.new(receipt:).run!
    end
  end

  describe "the extracted details shown in the receipt bin" do
    let(:extracted_data) do
      { total_amount_cents: 500, merchant_name: "Ace Hardware", merchant_url: }
    end

    def broadcast_html
      html = nil
      allow(ActionCable.server).to receive(:broadcast) { |_stream, content| html = content }
      described_class.new(receipt: build_receipt).run!
      html
    end

    context "when the merchant's URL is safe" do
      let(:merchant_url) { "https://acehardware.com" }

      it "broadcasts a link to it" do
        expect(broadcast_html).to include("Ace Hardware</a>").and include(%(href="https://acehardware.com"))
      end
    end

    context "when the merchant's URL is a javascript: URL" do
      let(:merchant_url) { "javascript:alert(1)" }

      it "broadcasts the merchant's name without the URL" do
        html = broadcast_html

        expect(html).to include("Ace Hardware")
        expect(html).not_to include("javascript:")
      end
    end
  end

  # The OpenAI request above is slow enough that a user can delete the
  # receipt (or its file) from under the job while it's in flight. Before the
  # fix, the final `@receipt.update!` would re-validate `attached: true`
  # against the now-gone attachment and raise ActiveRecord::RecordInvalid
  # ("File can't be blank") instead of just no-oping.
  it "does not raise when the receipt is deleted while the extraction request is in flight" do
    receipt = build_receipt

    stub_request(:post, "https://api.openai.com/v1/chat/completions")
      .to_return do |_request|
        # simulate a separate request (e.g. the user deleting the receipt from
        # the UI) racing the job, rather than mutating the job's own in-memory
        # object directly
        Receipt.find(receipt.id).destroy!
        { status: 200, body: ai_response_body, headers: { "Content-Type" => "application/json" } }
      end

    expect { described_class.new(receipt:).run! }.not_to raise_error
    expect(Receipt.exists?(receipt.id)).to be(false)
  end
end
