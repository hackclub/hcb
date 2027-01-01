# frozen_string_literal: true

require "rails_helper"

RSpec.describe TransactionCategoryMapping, type: :model do
  it "updates the transaction's ledger item when a category is set, changed or removed" do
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

    # Clearing a category destroys its mapping, so a manual "None" isn't kept yet
    TransactionCategoryService.new(model: ct).set!(slug: nil, assignment_strategy: "manual")
    expect(ledger_item.reload.category).to be_nil
    expect(ledger_item).to be_category_automatic
  end

  it "only updates the ledger item's category" do
    ct = create(:canonical_transaction)
    ledger_item = ct.reload.ledger_item
    ledger_item.update_columns(memo: "Not recomputed")

    expect { TransactionCategoryService.new(model: ct).set!(slug: "food-fun") }.not_to(change { ledger_item.versions.count })

    expect(ledger_item.reload.category).to eq("food-fun")
    expect(ledger_item.memo).to eq("Not recomputed")
  end

  it "does nothing for a transaction without a ledger item yet" do
    ct = build(:canonical_transaction)
    ct.save!(validate: false)
    ct.update_column(:ledger_item_id, nil)

    expect { TransactionCategoryMapping.create!(categorizable: ct, category: TransactionCategory.find_or_create_by!(slug: "food-fun")) }.not_to raise_error
  end

  it "can be destroyed after its transaction was" do
    ct = create(:canonical_transaction, category_slug: "food-fun")
    mapping = TransactionCategoryMapping.find_by!(categorizable: ct)
    ct.canonical_hashed_mappings.each(&:destroy!)
    ct.reload.destroy!

    expect { mapping.reload.destroy! }.not_to raise_error
  end
end
