# frozen_string_literal: true

require "rails_helper"

RSpec.describe LedgerFiltersHelper do
  it "writes link filters the ledger reads back unchanged" do
    param = helper.ledger_filters_param(direction: "revenue", start: Date.new(2026, 1, 1), end: Date.new(2026, 11, 30), merchant: nil)

    expect(JSON.parse(param)).to eq(
      "direction" => { "amount_cents" => { "$gt" => 0 } },
      "start" => { "datetime" => { "$gte" => "2026-01-01" } },
      "end" => { "datetime" => { "$lt" => "2026-12-01" } }
    )
    filters = Ledger::Query::Filters.new(JSON.parse(param))
    expect([filters[:direction], filters[:start], filters[:end]]).to eq(["revenue", "2026-01-01", "2026-11-30"])
  end

  it "leaves out the merchant link when the stored merchant ID can't be filtered on" do
    event = create(:event)

    [{}, { "network_id" => nil }, { "network_id" => "" }, { "network_id" => "1" * 256 }].each do |merchant|
      expect(helper.merchant_ledger_link(event, merchant)).to be_nil, "expected no link for #{merchant}"
    end
  end
end
