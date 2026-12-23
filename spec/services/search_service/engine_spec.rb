# frozen_string_literal: true

require "rails_helper"

RSpec.describe SearchService::Engine do
  describe "transaction amount filters" do
    def search(query, user)
      described_class.new(SearchService::Parser.new(query).run, user).run
    end

    let(:user) { create(:user) }
    let(:event) { create(:event) }

    before { create(:organizer_position, user:, event:) }

    def transaction(amount_cents)
      create(:canonical_transaction, amount_cents:, memo: "Stickers").tap do |ct|
        create(:canonical_event_mapping, canonical_transaction: ct, event:)
      end
    end

    it "leaves out transactions that don't match the amount" do
      small = transaction(-5_00)
      transaction(-50_00)

      expect(search("@txn [amount < 10] Stickers", user)).to contain_exactly(small)
    end

    it "matches amounts whose cents aren't exact in floating point" do
      match = transaction(-19_99)
      transaction(-19_98)

      expect(search("@txn [amount = 19.99] Stickers", user)).to contain_exactly(match)
    end
  end
end
