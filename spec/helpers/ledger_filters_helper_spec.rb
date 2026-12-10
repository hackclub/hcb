# frozen_string_literal: true

require "rails_helper"

RSpec.describe LedgerFiltersHelper do
  it "writes link filters the ledger reads back unchanged" do
    param = helper.ledger_filters_param(direction: "revenue", start: Date.new(2026, 1, 1), end: Date.new(2026, 11, 30), merchant: nil)

    expect(JSON.parse(param)).to eq({ "direction" => "revenue", "start" => "2026-01-01", "end" => "2026-11-30" })
    expect(Ledger::Query::Filters.new(JSON.parse(param)).values).to eq(JSON.parse(param))
  end
end
