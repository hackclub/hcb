# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::Event::TotalSpent do
  let(:event) { create(:event) }
  let(:card_grant) { create(:card_grant, event:) }

  # The grant's funding transfer is built by hand below, as ledger items.
  before { allow_any_instance_of(CardGrant).to receive(:transfer_money) }

  it "counts spending on the organization's card grants" do
    create_ledger_item(ledger: event.ledger, amount_cents: -1_000, type: "CardCharge")
    create_ledger_item(ledger: card_grant.ledger, amount_cents: -2_500, type: "CardCharge")

    expect(described_class.new(subject: event).calculate).to eq(3_500)
  end

  # Issuing a card grant moves money from the organization to the grant.
  it "leaves out money moved to the organization's card grants" do
    create_ledger_item(ledger: event.ledger, amount_cents: -10_000, type: "Disbursement::Outgoing", special_appearance: "card_grant")
    create_ledger_item(ledger: card_grant.ledger, amount_cents: 10_000, type: "Disbursement::Incoming", special_appearance: "card_grant")
    create_ledger_item(ledger: card_grant.ledger, amount_cents: -2_500, type: "CardCharge")

    expect(described_class.new(subject: event).calculate).to eq(2_500)
    expect(Metric::Event::TotalRaised.new(subject: event).calculate).to eq(0)
  end

  it "leaves out other organizations' spending" do
    create_ledger_item(ledger: event.ledger, amount_cents: -1_000, type: "CardCharge")
    create_ledger_item(ledger: create(:event).ledger, amount_cents: -9_000, type: "CardCharge")

    expect(described_class.new(subject: event).calculate).to eq(1_000)
  end
end
