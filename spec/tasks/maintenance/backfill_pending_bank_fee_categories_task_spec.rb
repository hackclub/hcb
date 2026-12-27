# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillPendingBankFeeCategoriesTask do
  def pending_bank_fee(**attrs)
    create(:canonical_pending_transaction, raw_pending_bank_fee_transaction: create(:raw_pending_bank_fee_transaction), **attrs)
  end

  it "collects uncategorized pending bank fees" do
    uncategorized = pending_bank_fee
    categorized = pending_bank_fee(category_slug: "rent")
    not_a_bank_fee = create(:canonical_pending_transaction)

    expect(described_class.collection).to contain_exactly(uncategorized)
    expect(described_class.collection).not_to include(categorized, not_a_bank_fee)
  end

  it "categorizes a pending bank fee as a fiscal sponsorship fee" do
    cpt = pending_bank_fee

    described_class.process(cpt)

    expect(cpt.reload.category.slug).to eq("fiscal-sponsorship-fees")
    expect(cpt.category_mapping).to be_automatic
  end
end
