# frozen_string_literal: true

require "rails_helper"

RSpec.describe BreakdownEngine::Tags do
  let(:event) { create(:event) }
  let(:tag) { event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted") }

  def tag_transaction(date:, amount_cents: -10_00)
    hcb_code = create(:canonical_transaction, date:, amount_cents:).local_hcb_code.tap(&:reload)
    HcbCodeTag.create!(hcb_code:, tag:)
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
end
