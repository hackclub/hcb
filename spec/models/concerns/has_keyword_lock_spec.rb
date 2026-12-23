# frozen_string_literal: true

require "rails_helper"

RSpec.describe HasKeywordLock do
  [:card_grant, :card_grant_setting].each do |factory|
    describe "on a #{factory}" do
      let(:event) { create(:event, :card_grant_event) }
      let(:record) do
        create(:canonical_pending_transaction, amount_cents: 10_000, event:, fronted: true)
        grant = create(:card_grant, event:, amount_cents: 1000)
        factory == :card_grant ? grant : event.reload.card_grant_setting
      end

      it "accepts regular expressions, plain names and blanks" do
        ["\\AApple[a-zA-Z]{0,2}\\z", "Hack Club", "a" * 1_000, "", nil].each do |pattern|
          record.keyword_lock = pattern
          expect(record).to be_valid, "expected #{pattern.inspect} to be valid"
        end
      end

      it "refuses patterns that don't compile, without repeating the pattern" do
        record.keyword_lock = "HCB["

        expect(record).not_to be_valid
        expect(record.errors[:keyword_lock]).to eq(["must be a valid regular expression (premature end of char-class)"])
      end

      it "refuses patterns that are too long" do
        record.keyword_lock = "a" * 1_001

        expect(record).not_to be_valid
        expect(record.errors[:keyword_lock]).to eq(["is too long (maximum is 1000 characters)"])
      end

      it "doesn't block other changes when an old pattern is invalid" do
        record.update_columns(keyword_lock: "HCB[")

        expect(record.reload.update(keyword_lock: "HCB[", merchant_lock: "123")).to be true
      end

      it "lets an old invalid pattern be cleared" do
        record.update_columns(keyword_lock: "HCB[")

        expect(record.reload.update(keyword_lock: nil)).to be true
      end
    end
  end

  it "lets a grant drop its own pattern when the organization's is invalid" do
    event = create(:event, :card_grant_event)
    create(:canonical_pending_transaction, amount_cents: 10_000, event:, fronted: true)
    grant = create(:card_grant, event:, amount_cents: 1000, keyword_lock: "HCB")
    event.reload.card_grant_setting.update_columns(keyword_lock: "HCB[")

    expect(CardGrant.find(grant.id).update(keyword_lock: nil)).to be true
  end
end
