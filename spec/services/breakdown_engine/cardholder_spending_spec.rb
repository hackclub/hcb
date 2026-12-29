# frozen_string_literal: true

require "rails_helper"

# The new homepage breaks down a user's own card spending: the charges on
# cards in their name, across every organization and grant.
RSpec.describe "BreakdownEngine cardholder spending" do
  include_context "card locking charges"

  before do
    allow(YellowPages::Merchant).to receive(:lookup).and_return(double(name: nil))
  end

  def charge(amount_cents:, settled_at: 1.day.ago, network_id: "1", category: "bakeries", **options)
    item = create_settled_card_charge(user:, settled_at:, amount_cents:, **options)
    CardCharge.find(item.linked_object_id).update_columns(merchant_network_id: network_id, merchant_category: category)
    item
  end

  def move_to_grant(item, card_grant)
    item.primary_mapping.update!(ledger: card_grant.ledger)
  end

  describe ".card_charge_items for a user" do
    it "takes the user's own charges, within the timeframe, and no one else's" do
      mine = charge(amount_cents: -10_00)
      charge(amount_cents: -20_00, settled_at: 2.years.ago)
      create_settled_card_charge(user: create(:user), settled_at: 1.day.ago)

      expect(BreakdownEngine.card_charge_items(user, start_date: 1.month.ago)).to contain_exactly(mine)
    end
  end

  describe BreakdownEngine::Sources do
    it "splits spending by organization card and grant card, net of refunds, largest first" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      other_event = create(:event, plan_type: Event::Plan::Standard)
      card_grant = create(:card_grant, event: other_event, user:, stripe_card: nil, purpose: "Robot parts")

      charge(amount_cents: -30_00)
      charge(amount_cents: 5_00)
      move_to_grant(charge(amount_cents: -50_00, charge_event: other_event), card_grant)

      rows = described_class.new(user).run

      expect(rows.map { |row| [row.name, row.grant?, row.amount_cents] }).to eq([
                                                                                  ["Robot parts", true, 50_00],
                                                                                  [event.name, false, 25_00]
                                                                                ])
    end
  end

  describe BreakdownEngine::Merchants do
    it "breaks down a user's spending by merchant" do
      charge(amount_cents: -30_00, network_id: "1")
      charge(amount_cents: -50_00, network_id: "2")

      expect(described_class.new(user).run.pluck(:value)).to eq([50.0, 30.0])
    end
  end
end
