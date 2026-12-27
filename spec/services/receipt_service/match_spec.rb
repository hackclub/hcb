# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptService::Match do
  let(:receipt) do
    Receipt.new(extracted_total_amount_cents: 12_34, extracted_card_last4: "4242", extracted_date: Date.new(2026, 11, 1),
                extracted_merchant_name: "acme", extracted_merchant_zip_code: "94110", data_extracted: true)
  end

  def candidate(ledger_item_id, **overrides)
    { ledger_item_id:, amount_cents: -12_34, merchant_amount_cents: nil, date: Date.new(2026, 11, 1), card_last_four: "4242",
      merchant_name: "ACME CORP", merchant_zip_code: "94110"
}.merge(overrides)
  end

  it "is a valid squished class" do
    expect(described_class).to be_squishling_valid
  end

  describe "the Ruby matcher" do
    def matcher_for(*candidates, extracted: receipt, **options)
      described_class.new(receipt:, candidates:, extracted:, **options)
    end

    it "picks the closest candidate" do
      far = candidate("far", amount_cents: -99_99, card_last_four: "1111", merchant_name: "OTHER")
      near = candidate("near")

      result = matcher_for(far, near).call

      expect(result.ledger_item_id).to eq("near")
      expect(result.confidence).to eq(1.0)
      expect(result.squished?).to be(false)
    end

    it "suggests nothing when every candidate is too far away" do
      result = matcher_for(candidate("a", amount_cents: -1, card_last_four: "1111", merchant_name: "OTHER", date: Date.new(2026, 1, 1), merchant_zip_code: "10001")).call

      expect(result.ledger_item_id).to be_nil
      expect(result.confidence).to eq(0.0)
    end

    it "breaks ties by candidate order instead of arbitrarily" do
      result = matcher_for(candidate("first"), candidate("second")).call

      expect(result.ledger_item_id).to eq("first")
    end

    it "suggests nothing for a receipt that hasn't been read" do
      result = matcher_for(candidate("a"), extracted: nil).call

      expect(result.ledger_item_id).to be_nil
    end

    it "gives partial credit for a date a few days off, and ignores the placeholder postal code" do
      off_by_three = matcher_for.distance(candidate("a", date: Date.new(2026, 11, 4)))
      placeholder_zip = matcher_for.distance(candidate("a", merchant_zip_code: "00000"))

      expect(off_by_three).to be_within(0.01).of((0.2 + 0.8 * (3 / 5r)) * 100 / 600 * 100)
      expect(placeholder_zip).to eq(0.0)
    end

    it "treats a card with no merchant name as a miss" do
      expect(matcher_for.distance(candidate("a", merchant_name: nil))).to be_within(0.01).of(50 / 600.0 * 100)
    end
  end

  describe "squishling_preview" do
    it "gives the model the receipt's file and the candidates, and none of the class's code" do
      receipt = create_bin_receipt(user: create(:user))

      preview = squishling_preview(described_class, receiver: described_class.new(receipt:, candidates: [candidate("a"), candidate("b")]))

      expect(preview[:system_prompt]).to include("The candidate transactions, as JSON", '"ledger_item_id": "a"', '"ledger_item_id": "b"', '"merchant_name": "ACME CORP"')
      expect(preview[:system_prompt]).not_to include("def distance", "MAX_DISTANCE", "extracted_")
      expect(preview[:images].size).to eq(1) # scaled down: not the file as uploaded
      expect(preview[:images].first.media_type).to eq("image/jpeg")
      expect(preview[:user_message]).not_to include("extracted_", "textual_content", "ledger_item_id")
      expect(preview[:step].model).to eq("gpt-5.6-terra")
    end
  end

  describe "apprentice mode" do
    let_it_be(:user) { create(:user) }
    let(:receipt) do
      create_bin_receipt(user:).tap do |receipt|
        receipt.update!(extracted_total_amount_cents: 12_34, extracted_card_last4: "4242", extracted_date: Date.new(2026, 11, 1),
                        extracted_merchant_name: "acme", data_extracted: true)
      end
    end
    let(:candidates) { [candidate("near"), candidate("other", card_last_four: "1111")] }

    # not `match`, which RSpec's a_string_matching calls
    subject(:matcher) { described_class.new(receipt:, candidates:, extracted: receipt) }

    def attach(io:, filename:, content_type:)
      receipt.file.attach(io:, filename:, content_type:)
    end

    it "runs the model on the receipt's file alongside the Ruby matcher, and returns the Ruby answer" do
      fake = fake_squishling { |llm| llm.step("gpt-5.6-terra").reply(ledger_item_id: "other", confidence: 0.9, rationale: "Looks like it") }

      result = matcher.call

      expect(result.ledger_item_id).to eq("near")
      expect(result.squished?).to be(false)
      expect(fake.requests.size).to eq(1)
      expect(fake.requests.first).to be_apprentice
      expect(fake.requests.first.images.size).to eq(1)
      expect(fake.requests.first.system_prompt).to include('"ledger_item_id": "near"', '"ledger_item_id": "other"')
      expect(fake.requests.first.arguments).to be_empty
      expect(fake.requests.first.context.keys).to contain_exactly("file")
    end

    it "scales an image down before it is sent" do
      fake = fake_squishling { |llm| llm.step(:any).reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }

      matcher.call

      sent = fake.requests.sole.images.sole
      expect(sent.media_type).to eq("image/jpeg")
      expect(sent.bytesize).to be < receipt.file.blob.byte_size
    end

    it "sends a PDF to the model as a document" do
      attach(io: StringIO.new("%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%EOF\n"), filename: "receipt.pdf", content_type: "application/pdf")
      fake = fake_squishling { |llm| llm.step(:any).reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }

      matcher.call

      expect(fake.requests.sole.documents.sole.media_type).to eq("application/pdf")
      expect(fake.requests.sole.images).to be_empty
    end

    it "sends a text file, such as a CSV export, as text" do
      attach(io: StringIO.new("date,total\n2026-11-01,12.34\n"), filename: "receipt.csv", content_type: "text/csv")
      fake = fake_squishling { |llm| llm.step(:any).reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }

      matcher.call

      expect(fake.requests.sole.context["file"]).to include("2026-11-01,12.34")
      expect(fake.requests.sole.images).to be_empty
    end

    it "names the call after the receipt, and records what each path picked under it and the request that answered" do
      fake_squishling { |llm| llm.step("gpt-5.6-terra").reply(ledger_item_id: "near", confidence: 0.8, rationale: nil) }

      matcher.shadow!

      run = match_runs.sole
      call_id = run.properties["call_id"]
      expect(call_id).to a_string_matching(/\Areceipt-match:#{receipt.id}:\h{8}-/)
      expect(run.user_id).to eq(user.id)
      expect(run.properties).to include("receipt_id" => receipt.id, "request_id" => "#{call_id}.1",
                                        "ruby_ledger_item_id" => "near", "llm_ledger_item_id" => "near", "agreed" => true, "error_class" => nil)
    end

    it "gives each call an id of its own, so a retried job's feedback finds the right request" do
      fake_squishling { |llm| llm.step(:any).reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }

      2.times { described_class.new(receipt:, candidates:, extracted: receipt).call }

      expect(match_runs.map { |run| run.properties["call_id"] }.uniq.size).to eq(2)
    end

    it "records when the model picks differently" do
      fake_squishling { |llm| llm.step(:any).reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }

      matcher.shadow!

      expect(match_runs.sole.properties).to include("ruby_ledger_item_id" => "near", "llm_ledger_item_id" => nil, "agreed" => false)
    end

    it "does not record a model pick outside the offered candidates" do
      fake_squishling { |llm| llm.step(:any).reply(ledger_item_id: "unoffered", confidence: 0.99, rationale: nil) }

      expect(matcher.call.ledger_item_id).to eq("near")
      expect(match_runs.sole.properties).to include("llm_ledger_item_id" => nil, "agreed" => nil)
      expect(match_runs.sole.properties["error_class"]).to be_present
    end

    it "returns the Ruby answer even when the model fails, and records the failure" do
      fake_squishling { |llm| llm.step(:any).fail(:server_error) }

      expect(matcher.call.ledger_item_id).to eq("near")
      expect(match_runs.sole.properties).to include("agreed" => nil, "llm_ledger_item_id" => nil, "request_id" => nil, "error_class" => "Squishling::LLMError")
    end

    it "records a file it can't make an image of as a failed run, without asking the model" do
      attach(io: StringIO.new("\x89PNG\r\n\x1A\nnot really"), filename: "broken.png", content_type: "image/png")

      assert_no_llm_call { expect(matcher.call.ledger_item_id).to eq("near") }
      expect(match_runs.sole.properties).to include("error_class" => "MiniMagick::Error", "request_id" => nil)
    end

    it "records a file that's over the size limit as a failed run, without asking the model" do
      Squishling.config.max_file_bytes = 100

      assert_no_llm_call { expect(matcher.call.ledger_item_id).to eq("near") }
      expect(match_runs.sole.properties).to include("error_class" => "Squishling::InputRejectedError", "request_id" => nil)
    ensure
      Squishling.config.max_file_bytes = Squishling::Configuration.new.max_file_bytes
    end

    describe "when the model doesn't read the receipt" do
      it "skips a receipt that's already on a transaction" do
        receipt.update!(receiptable: create(:ledger_item))

        assert_no_llm_call { matcher.call }
        expect(match_runs.count).to eq(0)
      end

      it "skips a receipt with no transactions to match" do
        assert_no_llm_call { described_class.new(receipt:, candidates: []).call }
        expect(match_runs.count).to eq(0)
      end
    end
  end
end
