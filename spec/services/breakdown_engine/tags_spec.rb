# frozen_string_literal: true

require "rails_helper"

RSpec.describe BreakdownEngine::Tags do
  let_it_be(:event) { create(:event) }
  let(:tag) { event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted") }

  def tag_transaction(date:, amount_cents: -10_00, ledger: event.ledger)
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
    item.update_columns(amount_cents:, datetime: date.in_time_zone, ct_count: 1)
    item.tags << tag
  end

  def run_for_year(year)
    start_date, end_date = BreakdownEngine.date_range(year.to_s)
    described_class.new(event, start_date:, end_date:).run
  end

  it "includes both the first and last day of a calendar-year timeframe" do
    tag_transaction(date: Date.new(2025, 1, 1), amount_cents: -10_00)
    tag_transaction(date: Date.new(2025, 12, 31), amount_cents: -5_00)
    tag_transaction(date: Date.new(2026, 1, 1), amount_cents: -100_00)

    expect(run_for_year(2025)).to eq([{ name: "🍕 Snacks", truncated: "Snacks", value: 15.0 }])
  end

  it "skips tagged spending on the organization's card grants" do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
    card_grant = create(:card_grant, event:, stripe_card: nil)
    tag_transaction(date: Date.current, amount_cents: -20_00)
    tag_transaction(date: Date.current, amount_cents: -5_00, ledger: card_grant.ledger)

    expect(described_class.new(event).run).to eq([{ name: "🍕 Snacks", truncated: "Snacks", value: 20.0 }])
  end
end
