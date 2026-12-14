# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::Query::Filters do
  it "rejects a value in any shape the filter menu doesn't produce" do
    [
      { "tag" => { "$gt" => 1 } },
      { "start" => "2024-01-01#{"0" * 200}" },
      { "minimum_amount" => 10**30 },
      { "merchant" => { "a" => 1 } },
      { "type" => "refund" },
      { "nor" => [] }
    ].each do |values|
      expect { described_class.new(values) }.to raise_error(Ledger::Query::Error), "expected #{values} to be rejected"
    end
  end

  it "rejects a query that isn't an object" do
    expect { described_class.parse([]) }.to raise_error(Ledger::Query::Error)
  end

  it "runs a parsed query as given and reads back only the clauses the filter menu writes" do
    query = { "$and" => [{ "tag" => { "$eq" => 5 } }, { "amount_cents" => { "$gte" => 1_250 } }] }
    filters = described_class.parse(query)

    expect(filters.values).to eq("tag" => 5)
    expect(filters.as_json).to eq(query)
  end

  it "rebuilds the query from the values it read once a filter changes" do
    filters = described_class.parse({ "$and" => [{ "tag" => { "$eq" => 5 } }, { "amount_cents" => { "$gte" => 1_250 } }] })

    expect(filters.merge("direction" => "revenue").as_json).to eq(
      "$and" => [{ "tag" => { "$eq" => 5 } }, { "amount_cents" => { "$gt" => 0 } }]
    )
  end

  it "keeps the end date inclusive" do
    item = create(:ledger_item, custom_memo: "Last day")
    ledger = create(:event).ledger
    Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
    item.update_columns(amount_cents: -100, ct_count: 1, datetime: Time.zone.parse("2026-10-14 23:00"))

    included = described_class.new({ "end" => "2026-10-14" }).to_query.execute(ledgers: [ledger])
    excluded = described_class.new({ "end" => "2026-10-13" }).to_query.execute(ledgers: [ledger])

    expect(included).to include(item)
    expect(excluded).not_to include(item)
  end
end
