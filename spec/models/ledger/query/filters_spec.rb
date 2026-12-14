# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::Query::Filters do
  it "rejects a value in any shape the filter menu doesn't produce" do
    [
      { "tag" => { "$gt" => 1 } },
      { "start" => "2024-01-01#{"0" * 200}" },
      { "minimum_amount" => 10**30 },
      { "merchant" => { "a" => 1 } },
      { "type" => "refund" }
    ].each do |values|
      expect { described_class.from_values(values) }.to raise_error(Ledger::Query::Error), "expected #{values} to be rejected"
    end
  end

  it "rejects a filter it doesn't know or a clause that isn't an object" do
    [{ "nor" => {} }, { "tag" => 1 }, { "start" => "2024-01-01" }].each do |clauses|
      expect { described_class.new(clauses) }.to raise_error(Ledger::Query::Error), "expected #{clauses} to be rejected"
    end
  end

  it "reads a value back only from the clause the filter menu writes" do
    filters = described_class.new(
      "tag" => { "tag" => { "$eq" => 5 } },
      "minimum_amount" => { "amount_cents" => { "$gte" => 1_250 } }
    )

    expect(filters[:tag]).to eq(5)
    expect(filters[:minimum_amount]).to be_nil
  end

  it "keeps the end date inclusive" do
    item = create(:ledger_item, custom_memo: "Last day")
    ledger = create(:event).ledger
    Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
    item.update_columns(amount_cents: -100, ct_count: 1, datetime: Time.zone.parse("2026-10-14 23:00"))

    included = described_class.from_values("end" => "2026-10-14").to_query.execute(ledgers: [ledger])
    excluded = described_class.from_values("end" => "2026-10-13").to_query.execute(ledgers: [ledger])

    expect(included).to include(item)
    expect(excluded).not_to include(item)
  end
end
