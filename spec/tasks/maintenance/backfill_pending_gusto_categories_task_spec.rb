# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillPendingGustoCategoriesTask do
  def column_pending_transaction(memo, **attrs)
    company_name, company_entry_description = memo.split(" ", 2)
    raw_pending_column_transaction = RawPendingColumnTransaction.create!(
      column_id: "acht_#{SecureRandom.hex(4)}",
      amount_cents: -100,
      date_posted: Date.current,
      column_transaction: { "company_name" => company_name, "company_entry_description" => company_entry_description },
      column_event_type: "ach.incoming_transfer.settled",
    )
    create(:canonical_pending_transaction, memo:, raw_pending_column_transaction:, **attrs)
  end

  it "collects uncategorized Gusto pending transactions from Column" do
    uncategorized = column_pending_transaction("GUSTO NET 123456")
    unlisted_code = column_pending_transaction("GUSTO ICD 123456")
    categorized = column_pending_transaction("GUSTO TAX 123456", category_slug: "rent")
    not_gusto = column_pending_transaction("PAYMENT TO GUSTO")
    not_column = create(:canonical_pending_transaction, memo: "GUSTO NET 123456")

    expect(described_class.collection).to contain_exactly(uncategorized, unlisted_code)
    expect(described_class.collection).not_to include(categorized, not_gusto, not_column)
  end

  it "categorizes a Gusto pending transaction" do
    cpt = column_pending_transaction("GUSTO FEE 123456")

    described_class.process(cpt)

    expect(cpt.reload.category.slug).to eq("other-fees")
  end
end
