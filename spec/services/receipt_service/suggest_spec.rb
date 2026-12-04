# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptService::Suggest do
  let(:user) { create(:user) }
  let(:event) { create(:event) }
  let(:stripe_card) { create(:stripe_card, :with_stripe_id, stripe_cardholder: create(:stripe_cardholder, user:), event:) }

  # A pending card charge on the user's card, missing its receipt.
  def create_pending_card_charge(amount_cents: -12_34)
    raw_pending_stripe_transaction = create(:raw_pending_stripe_transaction, stripe_card:, amount_cents:)
    canonical_pending_transaction = create(:canonical_pending_transaction, raw_pending_stripe_transaction:, amount_cents:, event:)
    canonical_pending_transaction.local_hcb_code.reload
  end

  def create_receipt_in_bin
    receipt = Receipt.new(user:, upload_method: :email_receipt_bin)
    receipt.file.attach(io: File.open(file_fixture("receipt.png")), filename: "receipt.png", content_type: "image/png")
    receipt.save!
    receipt
  end

  describe "#run!" do
    let(:receipt) { create_receipt_in_bin }

    before do
      # The suggestions are scored against what the extractor read off the
      # receipt; the extraction itself (OCR and an LLM call) is out of scope.
      allow(receipt).to receive(:has_textual_content?).and_return(true)
      allow(ReceiptService::Extract).to receive(:new).with(receipt:).and_return(instance_double(ReceiptService::Extract, run!: receipt))

      # The model also reads every receipt in the bin; unless an example scripts it, it finds no match.
      fake_squishling { |llm| llm.step(:any).reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }
    end

    it "writes a pairing with the charge's ledger item" do
      hcb_code = create_pending_card_charge
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: hcb_code.ledger_item_id))

      described_class.new(receipt:).run!

      pairing = SuggestedPairing.find_by!(receipt:, ledger_item: hcb_code.ledger_item)
      expect(pairing).to be_unreviewed
    end

    it "rescores a pairing it already wrote rather than duplicating it" do
      hcb_code = create_pending_card_charge
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: hcb_code.ledger_item_id))

      2.times { described_class.new(receipt:).run! }

      expect(SuggestedPairing.where(receipt:).count).to eq(1)
    end

    it "pairs the receipt automatically when a charge matches closely" do
      hcb_code = create_pending_card_charge(amount_cents: -12_34)
      receipt.update!(extracted_total_amount_cents: 12_34, extracted_card_last4: stripe_card.last4,
                      extracted_date: hcb_code.date, extracted_merchant_name: "merchant 1")
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: hcb_code.ledger_item_id))

      pairing = described_class.new(receipt:).run!

      expect(pairing).to be_accepted
      expect(receipt.reload.receiptable).to eq(hcb_code.ledger_item)
    end

    it "offers the newest charges when there are more than the matcher takes" do
      stub_const("ReceiptService::Match::MAX_CANDIDATES", 1)
      older, newer = 2.times.map { create_pending_card_charge.ledger_item }
      older.update_columns(datetime: 2.days.ago)
      newer.update_columns(datetime: 1.day.ago)
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: [older.id, newer.id]))
      fake = fake_squishling { |llm| llm.step("gpt-5.6-terra").reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }

      described_class.new(receipt:).run!

      expect(fake.requests.sole.system_prompt).to include(newer.public_id)
      expect(fake.requests.sole.system_prompt).not_to include(older.public_id)
    end

    it "doesn't match a receipt that's already on a transaction" do
      hcb_code = create_pending_card_charge
      receipt.update!(receiptable: hcb_code.ledger_item)
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: hcb_code.ledger_item_id))

      expect(described_class.new(receipt:).run!).to be_nil
      expect(SuggestedPairing.where(receipt:)).to be_empty
    end

    context "when the model reads the receipt" do
      let(:hcb_code) { create_pending_card_charge }
      let(:ledger_item) { hcb_code.ledger_item }

      before do
        allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: ledger_item.id))
      end

      it "has the model read the receipt alongside the matcher without changing what's suggested" do
        fake = fake_squishling { |llm| llm.step("gpt-5.6-terra").reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }

        described_class.new(receipt:).run!

        expect(fake.requests.size).to eq(1)
        expect(fake.requests.sole.system_prompt).to include(%("ledger_item_id": "#{ledger_item.public_id}"))
        expect(match_runs.sole.properties).to include("receipt_id" => receipt.id, "ruby_ledger_item_id" => nil, "llm_ledger_item_id" => nil)
        expect(SuggestedPairing.find_by!(receipt:, ledger_item:)).to be_unreviewed
      end

      it "has the model read a receipt the OCR couldn't, without suggesting anything from it" do
        allow(receipt).to receive(:has_textual_content?).and_return(false)
        fake = fake_squishling { |llm| llm.step("gpt-5.6-terra").reply(ledger_item_id: ledger_item.public_id, confidence: 0.9, rationale: nil) }

        expect(described_class.new(receipt:).run!).to be_nil

        expect(fake.requests.size).to eq(1)
        expect(SuggestedPairing.where(receipt:)).to be_empty
      end

      it "records an automatic attachment, which a later reversal is judged against" do
        fake_squishling { |llm| llm.step(:any).reply(ledger_item_id: ledger_item.public_id, confidence: 0.9, rationale: nil) }
        receipt.update!(extracted_total_amount_cents: 12_34, extracted_card_last4: stripe_card.last4,
                        extracted_date: hcb_code.date, extracted_merchant_name: "merchant 1")

        described_class.new(receipt:).run!

        expect(match_events.sole).to have_attributes(name: "Receipt auto-attached")
        expect(match_events.sole.properties).to include("receipt_id" => receipt.id, "ledger_item_id" => ledger_item.id, "human" => false)
        expect(Receipt::SendMatchFeedbackJob).not_to have_been_enqueued # a system event isn't feedback
      end
    end
  end
end
