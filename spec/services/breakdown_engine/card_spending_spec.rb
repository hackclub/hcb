# frozen_string_literal: true

require "rails_helper"

# Merchants and Users both break down the organization's card spending from its
# ledger.
RSpec.describe "BreakdownEngine card spending" do
  let_it_be(:event) { create(:event) }

  before do
    allow(YellowPages::Merchant).to receive(:lookup).and_return(double(name: nil))
  end

  def card_charge(amount_cents:, network_id: "1234", author: nil, ledger: event.ledger,
                  date: Date.current, status: "settled", name: "Corner Bakery")
    raw = create(:raw_pending_stripe_transaction)
    raw.update_columns(stripe_transaction: raw.stripe_transaction.merge("merchant_data" => { "name" => name, "network_id" => network_id }))
    # Creating the raw transaction links it to a new card charge
    charge = raw.card_charge
    charge.update_columns(merchant_network_id: network_id)

    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
    item.update_columns(amount_cents:, datetime: date.in_time_zone, ct_count: 1, status:,
                        linked_object_type: "CardCharge", linked_object_id: charge.id, author_id: author&.id)
    item
  end

  def card_grant_ledger
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
    create(:card_grant, event:, stripe_card: nil).ledger
  end

  describe BreakdownEngine::Merchants do
    it "totals spending by merchant, net of refunds, largest first" do
      card_charge(amount_cents: -30_00, network_id: "1")
      card_charge(amount_cents: 10_00, network_id: "1")
      card_charge(amount_cents: -50_00, network_id: "2", name: "Hardware Store")

      expect(described_class.new(event).run).to eq([
                                                     { name: "Hardware Store", truncated: "Hardware Store", value: 50.0 },
                                                     { name: "Corner Bakery", truncated: "Corner Bakery", value: 20.0 }
                                                   ])
    end

    it "counts pending charges and leaves out merchants refunded in full" do
      card_charge(amount_cents: -25_00, network_id: "1", status: "pending")
      card_charge(amount_cents: -10_00, network_id: "2", name: "Hardware Store")
      card_charge(amount_cents: 10_00, network_id: "2", name: "Hardware Store")

      expect(described_class.new(event).run).to eq([{ name: "Corner Bakery", truncated: "Corner Bakery", value: 25.0 }])
    end

    it "prefers the YellowPages name" do
      allow(YellowPages::Merchant).to receive(:lookup).with(network_id: "1").and_return(double(name: "bakery co"))
      card_charge(amount_cents: -30_00, network_id: "1")

      expect(described_class.new(event).run.first[:name]).to eq("Bakery Co")
    end

    it "skips card grants, other organizations, declined charges and other timeframes" do
      card_charge(amount_cents: -20_00)
      card_charge(amount_cents: -5_00, ledger: card_grant_ledger)
      card_charge(amount_cents: -5_00, ledger: create(:event).ledger)
      card_charge(amount_cents: -5_00, status: "declined")
      card_charge(amount_cents: -5_00, date: 2.years.ago.to_date)

      expect(described_class.new(event, start_date: 1.year.ago).run).to eq([{ name: "Corner Bakery", truncated: "Corner Bakery", value: 20.0 }])
    end
  end

  describe BreakdownEngine::Users do
    it "totals each team member's card spending, largest first" do
      alice = create(:organizer_position, event:).user
      bob = create(:organizer_position, event:).user
      outsider = create(:user)

      card_charge(amount_cents: -10_00, author: alice)
      card_charge(amount_cents: -40_00, author: bob)
      card_charge(amount_cents: -99_00, author: outsider)
      card_charge(amount_cents: -15_00, author: bob, status: "pending")
      card_charge(amount_cents: 15_00, author: bob)

      result = described_class.new(event).run
      expect(result.map { |user| [user[:name], user[:value]] }).to eq([[bob.initial_name, 40.0], [alice.initial_name, 10.0]])
    end

    it "skips what a team member spent on a card grant" do
      alice = create(:organizer_position, event:).user
      card_charge(amount_cents: -10_00, author: alice)
      card_charge(amount_cents: -40_00, author: alice, ledger: card_grant_ledger)

      expect(described_class.new(event).run.map { |user| user[:value] }).to eq([10.0])
    end
  end
end
