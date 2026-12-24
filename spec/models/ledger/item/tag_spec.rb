# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::Item::Tag, type: :model do
  let_it_be(:event) { create(:event) }
  let_it_be(:ledger_item) { create(:ledger_item) }
  let(:tag) { event.tags.create!(label: "Snacks", emoji: "🍕", color: "muted") }

  it "associates a ledger item with a top-level Tag" do
    join = described_class.create!(ledger_item:, tag:)

    expect(join.ledger_item).to eq(ledger_item)
    expect(join.tag).to eq(tag)
    # `belongs_to :tag` must resolve to ::Tag, not Ledger::Item::Tag itself.
    expect(join.tag).to be_a(::Tag)
  end

  it "exposes the tag's event" do
    join = described_class.create!(ledger_item:, tag:)

    expect(join.event).to eq(event)
  end

  it "is readable through the ledger item's tags association" do
    described_class.create!(ledger_item:, tag:)

    expect(ledger_item.reload.tags).to include(tag)
  end

  it "rejects a duplicate (ledger_item, tag) pair" do
    described_class.create!(ledger_item:, tag:)

    expect { described_class.create!(ledger_item:, tag:) }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  describe "broadcasting to the item's ledgers" do
    let(:ledger) { event.ledger }
    let(:stream) { "#{ledger.to_gid_param}:items" }
    let(:refresh) { a_string_including('action="refresh_ledger_items"', %(item="#{ledger_item.hashid}")) }

    before { Ledger::Mapping.create!(ledger:, ledger_item:, on_primary_ledger: true) }

    # The way Ledger::ItemsController#toggle_tag adds and removes them
    it "tells the item's ledgers when a tag is added" do
      expect { ledger_item.tags << tag }.to have_broadcasted_to(stream).with(refresh)
    end

    it "tells the item's ledgers when a tag is removed" do
      ledger_item.tags << tag

      expect { ledger_item.tags.destroy(tag) }.to have_broadcasted_to(stream).with(refresh)
    end
  end
end
