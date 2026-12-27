# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillSettledGustoCategoriesTask do
  def column_transaction(memo, **attrs)
    create(:canonical_transaction, memo:, transaction_source_type: "RawColumnTransaction", **attrs)
  end

  it "collects uncategorized Gusto transactions from Column" do
    uncategorized = column_transaction("GUSTO NET 123456")
    unlisted_code = column_transaction("GUSTO ICD 123456")
    categorized = column_transaction("GUSTO TAX 123456", category_slug: "rent")
    not_gusto = column_transaction("PAYMENT TO GUSTO")
    not_column = create(:canonical_transaction, memo: "GUSTO NET 123456")

    expect(described_class.collection).to contain_exactly(uncategorized, unlisted_code)
    expect(described_class.collection).not_to include(categorized, not_gusto, not_column)
  end

  it "categorizes a Gusto transaction" do
    ct = column_transaction("GUSTO CND 123456")

    described_class.process(ct)

    expect(ct.reload.category.slug).to eq("professional-fees-contractors")
  end
end
