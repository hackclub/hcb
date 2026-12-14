# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillLedgerItemCategoriesTask do
  def ledger_item_of(transaction)
    transaction.reload.ledger_item
  end

  describe "#collection" do
    it "includes items categorized on a settled or a pending transaction and leaves out the rest" do
      settled = ledger_item_of(create(:canonical_transaction, category_slug: "food-fun"))
      pending = ledger_item_of(create(:canonical_pending_transaction, category_slug: "travel"))
      uncategorized = ledger_item_of(create(:canonical_transaction))

      expect(described_class.new.collection).to include(settled, pending)
      expect(described_class.new.collection).not_to include(uncategorized)
    end
  end

  describe "#process" do
    it "caches the categories without refreshing anything else" do
      ct = create(:canonical_transaction, category_slug: "food-fun")
      ledger_item = ledger_item_of(ct)
      ledger_item.update_columns(category: nil, automatic_category: nil, manual_category: nil)

      expect { described_class.new.process(ledger_item) }.not_to(change { ledger_item.reload.versions.count })

      expect(ledger_item.automatic_category).to eq("food-fun")
      expect(ledger_item.manual_category).to be_nil
      expect(ledger_item.category).to eq("food-fun")
    end

    it "prefers the manual category" do
      ct = create(:canonical_transaction, category_slug: "food-fun")
      TransactionCategoryService.new(model: ct).set!(slug: "travel", assignment_strategy: "manual")
      ledger_item = ledger_item_of(ct)
      ledger_item.update_columns(category: nil, automatic_category: nil, manual_category: nil)

      described_class.new.process(ledger_item)

      expect(ledger_item.reload.manual_category).to eq("travel")
      expect(ledger_item.category).to eq("travel")
    end

    it "leaves an already current item alone" do
      ledger_item = ledger_item_of(create(:canonical_transaction, category_slug: "food-fun"))

      expect(ledger_item.category).to eq("food-fun")
      expect { described_class.new.process(ledger_item) }.not_to(change { ledger_item.reload.updated_at })
    end
  end
end
