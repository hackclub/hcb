# frozen_string_literal: true

require "rails_helper"

RSpec.describe BreakdownEngine do
  around do |example|
    travel_to(Time.zone.local(2026, 6, 15, 12)) { example.run }
  end

  describe ".date_range" do
    it "runs a rolling timeframe from its duration ago until now" do
      expect(described_class.date_range("Past year")).to eq([Time.zone.local(2025, 6, 15, 12), Time.current])
      expect(described_class.date_range("Past month")).to eq([Time.zone.local(2026, 5, 15, 12), Time.current])
    end

    it "spans a whole calendar year" do
      expect(described_class.date_range("2025")).to eq([Time.zone.local(2025).beginning_of_year, Time.zone.local(2025).end_of_year])
    end

    it "treats a missing or unknown timeframe as all time" do
      [nil, "", "All time", "Past decade", "Past week", "25", "20250"].each do |timeframe|
        expect(described_class.date_range(timeframe)).to eq([nil, Time.current]), "expected #{timeframe.inspect} to be all time"
      end
    end

    it "treats year 0 as all time, since Postgres can't store it" do
      expect(described_class.date_range("0000")).to eq([nil, Time.current])
    end
  end

  describe ".timeframes_for" do
    let_it_be(:event) { create(:event, created_at: Time.zone.local(2024, 6, 1)) }

    def add_items(count, year:, ledger: event.ledger, ct_count: 1)
      count.times do
        item = create(:ledger_item)
        Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
        item.update_columns(datetime: Time.zone.local(year, 3, 1), ct_count:)
      end
    end

    it "offers only all time when nothing qualifies" do
      expect(described_class.timeframes_for(create(:event, created_at: 1.week.ago))).to eq(["All time"])
    end

    it "offers a rolling timeframe only once the organization is older than it" do
      expect(described_class.timeframes_for(create(:event, created_at: 2.months.ago))).to eq(["All time", "Past month"])
      expect(described_class.timeframes_for(event)).to eq(["All time", "Past year", "Past month"])
    end

    it "offers calendar years with at least 10 ledger items, newest first" do
      add_items(10, year: 2024)
      add_items(12, year: 2025)
      add_items(9, year: 2023)

      expect(described_class.timeframes_for(event)).to eq(["All time", "Past year", "Past month", "2025", "2024"])
    end

    it "counts only this organization's ledger items that have transactions" do
      add_items(9, year: 2025)
      add_items(1, year: 2025, ledger: create(:event).ledger)
      add_items(1, year: 2025, ct_count: 0)

      expect(described_class.timeframes_for(event)).not_to include("2025")
    end

    it "skips calendar years when asked to" do
      add_items(10, year: 2025)

      expect(described_class.timeframes_for(event, years: false)).to eq(["All time", "Past year", "Past month"])
    end
  end
end
