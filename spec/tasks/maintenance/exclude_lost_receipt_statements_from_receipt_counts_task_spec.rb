# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::ExcludeLostReceiptStatementsFromReceiptCountsTask do
  before { allow(CloudflareBrowserRun).to receive(:pdf).and_return("%PDF-1.4") }

  def attach_receipt_to(ledger_item)
    receipt = Receipt.new(receiptable: ledger_item, upload_method: :api)
    receipt.file.attach(
      io: StringIO.new(File.binread(Rails.root.join("spec/fixtures/files/receipt.png"))),
      filename: "receipt.png", content_type: "image/png"
    )
    receipt.save!
    receipt
  end

  # Files a lost receipt statement and attaches its PDF to the ledger item.
  def attach_lost_receipt_statement_to(hcb_code)
    statement = LostReceipt::Statement.new(date: Date.current, merchant: "Stationery Shop", purpose: "Workshop supplies",
                                           signer_name: "Alex Example", confirmed: true,
                                           items_attributes: [{ description: "Notebooks", quantity: 1, unit_amount_cents: hcb_code.amount_cents.abs }])
    expect(statement.submit(receiptable: hcb_code)).to eq(true)
    statement.attach_pdf!
    statement.receipt
  end

  def ledger_item_with_lost_receipt_statement
    hcb_code = create(:canonical_pending_transaction, amount_cents: -100).local_hcb_code.reload
    attach_lost_receipt_statement_to(hcb_code)
    hcb_code.ledger_item.reload
  end

  describe "#collection" do
    it "holds the ledger items with a lost receipt statement" do
      with_statement = ledger_item_with_lost_receipt_statement
      without_statement = create(:canonical_pending_transaction, amount_cents: -100).local_hcb_code.reload.ledger_item
      attach_receipt_to(without_statement)

      expect(described_class.new.collection).to include(with_statement)
      expect(described_class.new.collection).not_to include(without_statement)
    end
  end

  describe "#process" do
    it "stops counting the statement, as the count did before the statement was excluded" do
      ledger_item = ledger_item_with_lost_receipt_statement
      attach_receipt_to(ledger_item)
      ledger_item.update_column(:receipt_count, 2)

      described_class.new.process(ledger_item)

      expect(ledger_item.reload.receipt_count).to eq(1)
    end

    it "leaves a correct count alone" do
      ledger_item = ledger_item_with_lost_receipt_statement
      expect(ledger_item.receipt_count).to eq(0)

      expect(ledger_item).not_to receive(:update_column)
      described_class.new.process(ledger_item)
    end
  end
end
