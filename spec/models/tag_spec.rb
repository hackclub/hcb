# frozen_string_literal: true

require "rails_helper"

RSpec.describe Tag, type: :model do
  let(:event) { create(:event) }

  it "belongs to its ledger's tag list and resolves the event through it" do
    tag = event.tag_list.tags.create!(label: "Snacks", emoji: "🍕", color: "muted")

    expect(tag.tag_list).to eq(event.ledger.tag_list)
    expect(tag.event).to eq(event)
    expect(event.tags).to contain_exactly(tag)
    expect(event.ledger.tags).to contain_exactly(tag)
  end

  it "keeps labels unique within a list, ignoring case" do
    event.tag_list.tags.create!(label: "Snacks", emoji: "🍕", color: "muted")
    duplicate = event.tag_list.tags.build(label: "snacks", emoji: "🎉", color: "red")

    expect(duplicate).not_to be_valid
    expect(duplicate.errors[:label]).to include("has already been taken")
  end

  it "allows the same label on another list" do
    event.tag_list.tags.create!(label: "Snacks", emoji: "🍕", color: "muted")
    other = create(:event).tag_list.tags.build(label: "Snacks", emoji: "🎉", color: "red")

    expect(other).to be_valid
  end

  it "shows a card grant's charges the event's tags" do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
    card_grant = create(:card_grant, event:)
    tag = event.tag_list.tags.create!(label: "Snacks", emoji: "🍕", color: "muted")

    expect(card_grant.ledger.tags).to contain_exactly(tag)
  end

  describe "#removal_confirmation_message" do
    let_it_be(:tag) { create(:tag) }

    it "warns that deleting can't be undone" do
      expect(tag.removal_confirmation_message).to eq("Are you sure you'd like to delete this tag? This can't be undone.")
    end

    it "counts the transactions the tag will be removed from" do
      2.times { create(:ledger_item).tags << tag }

      expect(tag.removal_confirmation_message).to eq("Are you sure you'd like to delete this tag? This can't be undone, and it will be removed from 2 transactions.")
    end

    it "gives the same message from the event's grouped counts" do
      unused_tag = create(:tag, event: tag.event)
      2.times { create(:ledger_item).tags << tag }
      counts = tag.event.tag_item_counts

      expect(counts).to eq(tag.id => 2)
      [tag, unused_tag].each do |t|
        expect(Tag.find(t.id).removal_confirmation_message(count: counts.fetch(t.id, 0))).to eq(Tag.find(t.id).removal_confirmation_message)
      end
    end
  end
end
