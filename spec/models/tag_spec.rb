# frozen_string_literal: true

require "rails_helper"

RSpec.describe Tag do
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
