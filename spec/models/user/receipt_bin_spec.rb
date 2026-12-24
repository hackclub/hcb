# frozen_string_literal: true

require "rails_helper"

RSpec.describe User::ReceiptBin do
  let_it_be(:user) { create(:user) }

  def create_receipt_in_bin
    receipt = Receipt.new(user:, upload_method: :api)
    receipt.file.attach(io: File.open(file_fixture("receipt.png")), filename: "receipt.png", content_type: "image/png")
    receipt.save!
    receipt
  end

  def create_pairing(receipt, hcb_code, distance: 10)
    SuggestedPairing.create!(receipt:, ledger_item: hcb_code.ledger_item, distance:)
  end

  describe "#suggested_receipt_pairings" do
    it "suggests the closest pairing for each receipt whose ledger item is still missing a receipt" do
      hcb_code = create(:canonical_pending_transaction, amount_cents: -10_00).local_hcb_code
      hcb_code.ledger_item.update_columns(receipt_required: true, receipt_count: 0)
      receipt = create_receipt_in_bin
      create_pairing(receipt, hcb_code, distance: 30)
      closest = create_pairing(receipt, create(:canonical_pending_transaction, amount_cents: -10_00).local_hcb_code, distance: 5)
      closest.ledger_item.update_columns(receipt_required: true, receipt_count: 0)

      expect(user.receipt_bin.suggested_receipt_pairings).to eq([closest])
    end

    it "leaves out pairings whose ledger item already has a receipt" do
      receipted = create(:canonical_pending_transaction, amount_cents: -10_00).local_hcb_code
      receipted.ledger_item.update_columns(receipt_required: true, receipt_count: 1)
      create_pairing(create_receipt_in_bin, receipted)

      expect(user.receipt_bin.suggested_receipt_pairings).to be_empty
    end

    it "suggests the next closest pairing when the best-ranked charge already has a receipt" do
      receipt = create_receipt_in_bin
      stale = create_pairing(receipt, create(:canonical_pending_transaction).local_hcb_code, distance: 5)
      stale.ledger_item.update_columns(receipt_required: true, receipt_count: 1)
      eligible = create_pairing(receipt, create(:canonical_pending_transaction).local_hcb_code, distance: 10)
      eligible.ledger_item.update_columns(receipt_required: true, receipt_count: 0)

      expect(user.receipt_bin.suggested_receipt_pairings).to eq([eligible])
    end

    it "picks the newest charge on a distance tie" do
      receipt = create_receipt_in_bin
      older, newer = [2.days.ago, 1.day.ago].map do |time|
        hcb_code = create(:canonical_pending_transaction, amount_cents: -10_00).local_hcb_code
        hcb_code.ledger_item.update_columns(datetime: time, receipt_required: true, receipt_count: 0)
        create_pairing(receipt, hcb_code)
      end

      expect(user.receipt_bin.suggested_receipt_pairings).to eq([newer])
      expect(user.receipt_bin.suggested_receipt_pairings).not_to include(older)
    end

    it "leaves out a receipt once two of its suggestions have been ignored" do
      ignored_twice = create_receipt_in_bin
      2.times { create_pairing(ignored_twice, create(:canonical_pending_transaction).local_hcb_code).mark_ignored! }
      left_out = create_pairing(ignored_twice, create(:canonical_pending_transaction).local_hcb_code)
      left_out.ledger_item.update_columns(receipt_required: true, receipt_count: 0)
      suggested = create_pairing(create_receipt_in_bin, create(:canonical_pending_transaction).local_hcb_code)
      suggested.ledger_item.update_columns(receipt_required: true, receipt_count: 0)

      expect(user.receipt_bin.suggested_receipt_pairings).to eq([suggested])
    end

    it "still suggests a receipt after only one of its suggestions has been ignored" do
      receipt = create_receipt_in_bin
      create_pairing(receipt, create(:canonical_pending_transaction).local_hcb_code).mark_ignored!
      suggested = create_pairing(receipt, create(:canonical_pending_transaction).local_hcb_code)
      suggested.ledger_item.update_columns(receipt_required: true, receipt_count: 0)

      expect(user.receipt_bin.suggested_receipt_pairings).to eq([suggested])
    end

    it "leaves out a receipt ignored twice, but not one ignored once, when given a receipt" do
      left_out, suggested = [2, 1].map do |ignores|
        receipt = create_receipt_in_bin
        ignores.times { create_pairing(receipt, create(:canonical_pending_transaction).local_hcb_code).mark_ignored! }
        pairing = create_pairing(receipt, create(:canonical_pending_transaction).local_hcb_code)
        pairing.ledger_item.update_columns(receipt_required: true, receipt_count: 0)
        pairing
      end

      expect(user.receipt_bin.suggested_receipt_pairings(receipt: left_out.receipt)).to be_empty
      expect(user.receipt_bin.suggested_receipt_pairings(receipt: suggested.receipt)).to eq([suggested])
    end
  end
end
