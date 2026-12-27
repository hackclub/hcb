# frozen_string_literal: true

require "rails_helper"

RSpec.describe BreakdownEngine::Heatmap do
  let(:event) { create(:event) }

  around do |example|
    # A Wednesday
    travel_to(Time.zone.local(2026, 6, 17, 12)) { example.run }
  end

  def add_item(date:, amount_cents:, ledger: event.ledger, status: "settled")
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
    item.update_columns(amount_cents:, datetime: date.in_time_zone.change(hour: 15), ct_count: 1, status:)
  end

  it "covers 53 whole weeks, Sunday to Saturday, ending with the current week" do
    heatmap = described_class.new(event).run[:heatmap]

    expect(heatmap.size).to eq(53 * 7)
    expect(heatmap.keys.first).to eq("2025-06-15")
    expect(heatmap.keys.last).to eq("2026-06-20")
  end

  it "nets each day's ledger items and counts them" do
    add_item(date: Date.new(2026, 6, 1), amount_cents: 100_00)
    add_item(date: Date.new(2026, 6, 1), amount_cents: -30_00)
    add_item(date: Date.new(2026, 6, 2), amount_cents: -50_00)

    result = described_class.new(event).run

    expect(result[:heatmap]["2026-06-01"]).to eq(70_00)
    expect(result[:heatmap]["2026-06-02"]).to eq(-50_00)
    expect(result[:transactions_count]).to eq(3)
    expect(result[:maximum_positive_change]).to eq(70_00)
    expect(result[:maximum_negative_change]).to eq(-50_00)
  end

  it "leaves out items outside the grid, on other ledgers, or hidden from the ledger" do
    add_item(date: Date.new(2025, 6, 14), amount_cents: -10_00)
    add_item(date: Date.new(2026, 6, 1), amount_cents: -10_00, ledger: create(:event).ledger)
    add_item(date: Date.new(2026, 6, 1), amount_cents: 0, status: "declined")

    result = described_class.new(event).run

    expect(result[:heatmap].values).to all(eq(0))
    expect(result[:transactions_count]).to eq(0)
  end
end
