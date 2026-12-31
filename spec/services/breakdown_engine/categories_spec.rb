# frozen_string_literal: true

require "rails_helper"

RSpec.describe BreakdownEngine::Categories do
  let_it_be(:event) { create(:event) }

  # Categories live on the item's transactions, not on the item itself
  def add_item(linked_object_type, amount_cents, category: nil, ledger: event.ledger, date: Date.current)
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
    create(:canonical_transaction, ledger_item: item, category_slug: category) if category
    # Attaching transactions refreshes the item's cached columns from them, so pin them afterwards
    item.update_columns(amount_cents:, datetime: date.in_time_zone, linked_object_type:, ct_count: 1)
    item
  end

  def slices(**options)
    described_class.new(event, **options).run.map { |slice| [slice[:name], slice[:value]] }
  end

  it "totals all spending by transaction category, largest first" do
    add_item("CardCharge", -40_00, category: "food-fun")
    add_item("Reimbursement::ExpensePayout", -20_00, category: "food-fun")
    add_item("AchTransfer", -100_50, category: "rent")
    add_item("Donation", 500_00, category: "donations")

    expect(described_class.new(event).run).to eq([
                                                   { name: "Rent", truncated: "Rent", value: 100.5 },
                                                   { name: "Food / fun", truncated: "Food / fun", value: 60.0 }
                                                 ])
  end

  it "shows spending without a category as Uncategorized" do
    add_item("Wire", -30_00)
    add_item("AchTransfer", -70_00, category: "rent")

    expect(slices).to eq([["Rent", 70.0], ["Uncategorized", 30.0]])
  end

  it "folds categories under 5% of spending into Other, last" do
    add_item("AchTransfer", -91_00, category: "rent")
    add_item("CardCharge", -5_00, category: "travel")
    add_item("CardCharge", -3_00, category: "prizes")
    add_item("CardCharge", -1_00)

    expect(slices).to eq([["Rent", 91.0], ["Travel", 5.0], ["Other", 4.0]])
  end

  it "counts a card grant's funding once, not what the grant was then spent on" do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
    card_grant = create(:card_grant, event:, stripe_card: nil)
    add_item("Disbursement::Outgoing", -50_00, category: "grants")
    add_item("CardCharge", -20_00, category: "travel", ledger: card_grant.ledger)

    expect(slices).to eq([["Grants", 50.0]])
  end

  it "skips other organizations and other timeframes" do
    add_item("CardCharge", -10_00, category: "travel")
    add_item("CardCharge", -5_00, category: "travel", ledger: create(:event).ledger)
    add_item("CardCharge", -5_00, category: "travel", date: 2.years.ago.to_date)

    expect(slices(start_date: 1.year.ago)).to eq([["Travel", 10.0]])
  end

  it "adds up to the money flow chart's spending" do
    add_item("CardCharge", -40_00, category: "food-fun")
    add_item("AchTransfer", -1_00, category: "rent")
    add_item("Wire", -30_00)

    expect(slices.sum(&:last)).to eq(BreakdownEngine::MoneyFlow.new(event).run[:money_out_cents] / 100.0)
  end

  it "is empty without spending" do
    add_item("Donation", 500_00, category: "donations")

    expect(slices).to be_empty
  end
end
