# frozen_string_literal: true

require "rails_helper"

RSpec.describe BlazerRailsUrl do
  describe ".column?" do
    it "matches columns with the rails_url_for_ prefix" do
      expect(described_class.column?("rails_url_for_ledger_item")).to be(true)
      expect(described_class.column?("rails_url_for_")).to be(true)
    end

    it "ignores other columns" do
      expect(described_class.column?("url")).to be(false)
      expect(described_class.column?("ledger_item_rails_url_for")).to be(false)
      expect(described_class.column?(nil)).to be(false)
    end
  end

  describe ".paths_for" do
    it "links hashid models to their hashid path" do
      item = create(:ledger_item)
      value = "Ledger::Item;#{item.id}"

      expect(described_class.paths_for([value])).to eq(value => "/transactions/#{item.hashid}")
    end

    it "links slugged models to their slug path" do
      event = create(:event)
      value = "Event;#{event.id}"

      expect(described_class.paths_for([value])).to eq(value => "/#{event.slug}")
    end

    it "loads each model's records in one query" do
      items = create_list(:ledger_item, 3)
      values = items.map { |item| "Ledger::Item;#{item.id}" }

      count = 0
      callback = ->(*, payload) { count += 1 if payload[:sql].include?(%("ledger_items")) }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.paths_for(values)
      end

      expect(count).to eq(1)
    end

    it "skips values that aren't Model;ID references" do
      expect(described_class.paths_for(["hello", "Event;", ";1", "event;1", "Event;1;2", 5, nil])).to eq({})
    end

    it "skips names that aren't Active Record models" do
      expect(described_class.paths_for(["Kernel;1", "ApplicationRecord;1", "NotAModel;1"])).to eq({})
    end

    it "skips missing records" do
      expect(described_class.paths_for(["Event;0"])).to eq({})
    end

    it "skips records without a route" do
      mapping = create(:canonical_event_mapping)

      expect(described_class.paths_for(["CanonicalEventMapping;#{mapping.id}"])).to eq({})
    end
  end
end
