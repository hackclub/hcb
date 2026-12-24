# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptService::Suggest do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }
  let_it_be(:stripe_card) { create(:stripe_card, :with_stripe_id, stripe_cardholder: create(:stripe_cardholder, user:), event:) }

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
      allow(ReceiptService::Extract).to receive(:new).with(receipt:).and_return(instance_double(ReceiptService::Extract, run!: receipt))
      allow(Rails.cache).to receive(:increment).and_return(1)
    end

    it "writes a pairing with the charge's ledger item" do
      hcb_code = create_pending_card_charge
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: hcb_code.ledger_item_id))

      described_class.new(receipt:).run!

      pairing = SuggestedPairing.find_by!(receipt:, ledger_item: hcb_code.ledger_item)
      expect(pairing).to be_unreviewed
      expect(Receipt::ShadowMatchJob).not_to have_been_enqueued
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

    it "auto-attaches to an eligible charge instead of a closer stale pairing" do
      stale = create_pending_card_charge.ledger_item
      stale.update_columns(receipt_count: 1)
      SuggestedPairing.create!(receipt:, ledger_item: stale, distance: 0)
      hcb_code = create_pending_card_charge
      receipt.update!(extracted_total_amount_cents: 12_34, extracted_card_last4: stripe_card.last4,
                      extracted_date: hcb_code.date, extracted_merchant_name: "merchant 1")
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: hcb_code.ledger_item_id))

      expect(described_class.new(receipt:).run!).to be_accepted
      expect(receipt.reload.receiptable).to eq(hcb_code.ledger_item)
    end

    it "leaves the emailed receipt in the bin when the selected charge gets another receipt before acceptance" do
      hcb_code = create_pending_card_charge
      ledger_item = hcb_code.ledger_item
      other_receipt = create_receipt_in_bin
      receipt.update!(extracted_total_amount_cents: 12_34, extracted_card_last4: stripe_card.last4,
                      extracted_date: hcb_code.date, extracted_merchant_name: "merchant 1")
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: ledger_item.id))
      allow(SuggestedPairing).to receive(:closest_eligible_first).and_wrap_original do |method|
        scope = method.call
        allow(scope).to receive(:first).and_wrap_original do |first|
          first.call.tap do
            other_receipt.update!(receiptable: ledger_item)
            ledger_item.reload.map!
            expect(ledger_item.reload).not_to be_missing_receipt
          end
        end
        scope
      end

      described_class.new(receipt:).run!

      expect(receipt.reload.receiptable).to be_nil
      expect(receipt.suggested_pairings.sole).to be_unreviewed
    end

    it "offers the newest charges when there are more than the matcher takes" do
      Flipper.enable_actor(:receipt_matching_shadow, user)
      stub_const("ReceiptService::Match::MAX_CANDIDATES", 1)
      older, newer = 2.times.map { create_pending_card_charge.ledger_item }
      older.update_columns(datetime: 2.days.ago)
      newer.update_columns(datetime: 1.day.ago)
      receipt.update!(extracted_total_amount_cents: 12_34, extracted_card_last4: stripe_card.last4,
                      extracted_date: older.datetime.to_date, extracted_merchant_name: "merchant 1")
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: [older.id, newer.id]))
      fake = fake_squishling { |llm| llm.step("gpt-5.6-terra").reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }

      perform_enqueued_jobs(only: Receipt::ShadowMatchJob) { described_class.new(receipt:).run!(resuggestion: true) }

      expect(fake.requests.sole.system_prompt).to include(newer.public_id)
      expect(fake.requests.sole.system_prompt).not_to include(older.public_id)
      expect(SuggestedPairing.where(receipt:).count).to eq(2)
    end

    it "doesn't match a receipt that's already on a transaction" do
      hcb_code = create_pending_card_charge
      receipt.update!(receiptable: hcb_code.ledger_item)
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: hcb_code.ledger_item_id))

      expect(described_class.new(receipt:).run!).to be_nil
      expect(SuggestedPairing.where(receipt:)).to be_empty
    end

    it "restores suggestions without re-extracting, reopening reviewed rows, or auto-attaching again" do
      previous_item = create_pending_card_charge.ledger_item
      new_item = create_pending_card_charge.ledger_item
      receipt.update!(data_extracted: true, extracted_total_amount_cents: 12_34, extracted_card_last4: stripe_card.last4)
      previous = SuggestedPairing.create!(receipt:, ledger_item: previous_item, distance: 10, aasm_state: "reversed")
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: [previous_item.id, new_item.id]))
      expect(ReceiptService::Extract).not_to receive(:new)

      described_class.new(receipt:).run!(resuggestion: true)

      expect(receipt.reload.receiptable).to be_nil
      expect(previous.reload).to be_reversed
      expect(SuggestedPairing.find_by!(receipt:, ledger_item: new_item)).to be_unreviewed
    end

    it "does not overwrite a manual link made before the pairing write" do
      item = create_pending_card_charge.ledger_item
      manual_item = create(:ledger_item)
      allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: item.id))
      allow(ReceiptService::Match).to receive(:candidate).and_wrap_original do |method, ledger_item|
        Receipt.find(receipt.id).update!(receiptable: manual_item)
        method.call(ledger_item)
      end

      expect(described_class.new(receipt:).run!).to be_nil

      expect(receipt.reload.receiptable).to eq(manual_item)
      expect(SuggestedPairing.where(receipt:)).to be_empty
    end

    context "when the model reads the receipt" do
      let(:hcb_code) { create_pending_card_charge }
      let(:ledger_item) { hcb_code.ledger_item }

      before do
        Flipper.enable_actor(:receipt_matching_shadow, user)
        allow(user).to receive(:card_charges_missing_receipt).and_return(Ledger::Item.where(id: ledger_item.id))
      end

      it "has the model read the receipt alongside the matcher without changing what's suggested" do
        fake = fake_squishling { |llm| llm.step("gpt-5.6-terra").reply(ledger_item_id: nil, confidence: 0.0, rationale: nil) }

        described_class.new(receipt:).run!

        expect(fake.requests).to be_empty
        expect(SuggestedPairing.find_by!(receipt:, ledger_item:)).to be_unreviewed
        perform_enqueued_jobs(only: Receipt::ShadowMatchJob)
        expect(fake.requests.size).to eq(1)
        expect(fake.requests.sole.system_prompt).to include(%("ledger_item_id": "#{ledger_item.public_id}"))
        expect(match_runs.sole.properties).to include("receipt_id" => receipt.id, "ruby_ledger_item_id" => nil, "llm_ledger_item_id" => nil)
        expect(SuggestedPairing.find_by!(receipt:, ledger_item:)).to be_unreviewed
      end

      it "has the model read a receipt the OCR couldn't, without suggesting anything from it" do
        allow(ReceiptService::Extract).to receive(:new).with(receipt:).and_return(instance_double(ReceiptService::Extract, run!: nil))
        fake = fake_squishling { |llm| llm.step("gpt-5.6-terra").reply(ledger_item_id: ledger_item.public_id, confidence: 0.9, rationale: nil) }

        expect(described_class.new(receipt:).run!).to be_nil

        perform_enqueued_jobs(only: Receipt::ShadowMatchJob)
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
        perform_enqueued_jobs(only: Receipt::ShadowMatchJob)

        expect(match_runs.sole.properties).to include("llm_ledger_item_id" => ledger_item.public_id, "ruby_ledger_item_id" => ledger_item.public_id)
        expect(match_events.sole.properties).not_to have_key("awaiting_shadow")
      end

      it "sends feedback for an action taken before the shadow finishes" do
        fake_squishling { |llm| llm.step(:any).reply(ledger_item_id: ledger_item.public_id, confidence: 0.9, rationale: nil) }
        described_class.new(receipt:).run!

        ReceiptService::MatchLog.record!(receipt:, kind: "suggestion_accepted", ledger_item:, user:)
        expect(Receipt::SendMatchFeedbackJob).not_to have_been_enqueued

        perform_enqueued_jobs(only: Receipt::ShadowMatchJob)
        expect(Receipt::SendMatchFeedbackJob).to have_been_enqueued.with(hash_including("sentiment" => "like"))
      end

      it "skips the shadow if the hourly cap is exceeded" do
        allow(Rails.cache).to receive(:increment).and_return(51)
        described_class.new(receipt:).run!

        assert_no_llm_call { perform_enqueued_jobs(only: Receipt::ShadowMatchJob) }
        expect(match_runs).to be_empty
        expect(SuggestedPairing.find_by!(receipt:, ledger_item:)).to be_unreviewed
      end
    end
  end
end
