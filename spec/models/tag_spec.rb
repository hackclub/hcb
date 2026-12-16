# frozen_string_literal: true

require "rails_helper"

RSpec.describe Tag do
  describe "#removal_confirmation_message" do
    let(:tag) { create(:tag) }

    it "warns that deleting can't be undone" do
      expect(tag.removal_confirmation_message).to eq("Are you sure you'd like to delete this tag? This can't be undone.")
    end

    it "counts the transactions the tag will be removed from" do
      2.times { create(:ledger_item).tags << tag }

      expect(tag.removal_confirmation_message).to eq("Are you sure you'd like to delete this tag? This can't be undone, and it will be removed from 2 transactions.")
    end
  end
end
