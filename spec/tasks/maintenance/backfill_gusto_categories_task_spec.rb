# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillGustoCategoriesTask do
  def settled(ledger_item, memo, **attrs)
    create(:canonical_transaction, ledger_item:, memo:, transaction_source_type: "RawColumnTransaction", **attrs)
  end

  def pending(ledger_item, memo, **attrs)
    company_name, company_entry_description = memo.split(" ", 2)
    raw_pending_column_transaction = RawPendingColumnTransaction.create!(
      column_id: "acht_#{SecureRandom.hex(4)}",
      amount_cents: -100,
      date_posted: Date.current,
      column_transaction: { "company_name" => company_name, "company_entry_description" => company_entry_description },
      column_event_type: "ach.incoming_transfer.settled",
    )
    create(:canonical_pending_transaction, ledger_item:, memo:, raw_pending_column_transaction:, **attrs)
  end

  it "collects items with Gusto transactions where nothing is categorized" do
    uncategorized = create(:ledger_item)
    settled(uncategorized, "GUSTO NET 123456")
    pending(uncategorized, "GUSTO NET 123456")

    still_pending = create(:ledger_item)
    pending(still_pending, "GUSTO TAX 123456")

    unlisted_code = create(:ledger_item)
    settled(unlisted_code, "GUSTO ICD 123456")

    settled_categorized = create(:ledger_item)
    settled(settled_categorized, "GUSTO NET 123456", category_slug: "hr")
    pending(settled_categorized, "GUSTO NET 123456")

    pending_categorized = create(:ledger_item)
    settled(pending_categorized, "GUSTO NET 123456")
    pending(pending_categorized, "GUSTO NET 123456", category_slug: "hr")

    not_gusto = create(:ledger_item)
    settled(not_gusto, "PAYMENT TO GUSTO")

    not_column = create(:ledger_item)
    create(:canonical_transaction, ledger_item: not_column, memo: "GUSTO NET 123456")

    # A categorized transaction with no ledger item mustn't exclude everything
    create(:canonical_transaction, category_slug: "rent").update_column(:ledger_item_id, nil)

    expect(described_class.collection).to contain_exactly(uncategorized, still_pending, unlisted_code)
    expect(described_class.collection).not_to include(settled_categorized, pending_categorized, not_gusto, not_column)
  end

  it "categorizes both the settled and the pending transaction" do
    item = create(:ledger_item)
    ct = settled(item, "GUSTO CND 123456")
    cpt = pending(item, "GUSTO CND 123456")

    described_class.process(item)

    expect(ct.reload.category.slug).to eq("professional-fees-contractors")
    expect(cpt.reload.category.slug).to eq("professional-fees-contractors")
  end

  it "categorizes a transaction that's still pending" do
    item = create(:ledger_item)
    cpt = pending(item, "GUSTO FEE 123456")

    described_class.process(item)

    expect(cpt.reload.category.slug).to eq("other-fees")
  end

  it "leaves an item alone if a transaction was categorized after it was collected" do
    item = create(:ledger_item)
    ct = settled(item, "GUSTO NET 123456", category_slug: "hr")
    cpt = pending(item, "GUSTO NET 123456")

    described_class.process(item)

    expect(ct.reload.category.slug).to eq("hr")
    expect(cpt.reload.category).to be_nil
  end
end
