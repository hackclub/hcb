# frozen_string_literal: true

require "rails_helper"

RSpec.describe TransactionCategoryMapping, type: :model do
  it "refreshes the transaction's ledger item when a category is set, changed or removed" do
    ct = create(:canonical_transaction)
    ledger_item = ct.reload.ledger_item
    expect(ledger_item.category).to be_nil
    expect(ledger_item).to be_category_automatic

    TransactionCategoryService.new(model: ct).set!(slug: "food-fun", assignment_strategy: "automatic")
    expect(ledger_item.reload.category).to eq("food-fun")
    expect(ledger_item).to be_category_automatic

    TransactionCategoryService.new(model: ct).set!(slug: "travel", assignment_strategy: "manual")
    expect(ledger_item.reload.category).to eq("travel")
    expect(ledger_item).to be_category_manual

    TransactionCategoryService.new(model: ct).set!(slug: nil, assignment_strategy: "manual")
    expect(ledger_item.reload.category).to be_nil
  end

  it "does nothing for a transaction without a ledger item yet" do
    ct = build(:canonical_transaction)
    ct.save!(validate: false)
    ct.update_column(:ledger_item_id, nil)

    expect { TransactionCategoryMapping.create!(categorizable: ct, category: TransactionCategory.find_or_create_by!(slug: "food-fun")) }.not_to raise_error
  end
end
