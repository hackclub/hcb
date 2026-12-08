# frozen_string_literal: true

require "rails_helper"

# The cardholder's missing receipts ledger (User#missing_receipts_ledger) holds
# exactly the charges User#card_charges_missing_receipt lists, kept in step by
# the item's own hooks.
RSpec.describe Ledger::Item, "missing receipts ledger", type: :model do
  include_context "card locking charges"

  let(:now) { Time.zone.parse("2026-10-10 12:00:00") }

  before { travel_to(now) }

  def ledger_items(of = user) = of.missing_receipts_ledger.reload.items

  it "adds a card charge that needs a receipt to the cardholder's ledger, mapped by the system" do
    charge = create_settled_card_charge(user:, settled_at: 1.day.ago)

    expect(ledger_items).to contain_exactly(charge)
    mapping = charge.ledger_mappings.find_by(ledger: user.missing_receipts_ledger)
    expect(mapping).not_to be_on_primary_ledger
    expect(mapping.mapped_by).to be_nil
    expect(user.card_charges_missing_receipt).to contain_exactly(charge)
  end

  it "removes the charge once a receipt is uploaded, and puts it back if that receipt is deleted" do
    charge = create_settled_card_charge(user:, settled_at: 1.day.ago)

    receipt = attach_receipt(charge, uploaded_by: user)
    expect(charge.reload.receipt_count).to eq(1)
    expect(ledger_items).to be_empty

    receipt.destroy!
    expect(charge.reload.receipt_count).to eq(0)
    expect(ledger_items).to contain_exactly(charge)
  end

  it "removes the charge once it is marked no/lost" do
    charge = create_settled_card_charge(user:, settled_at: 1.day.ago)

    charge.no_or_lost_receipt!

    expect(ledger_items).to be_empty
    expect(user.card_charges_missing_receipt).to be_empty
  end

  it "never adds a charge that was uploaded for before the hooks saw it, or one on a salary account" do
    uploaded = create_settled_card_charge(user:, settled_at: 2.days.ago, uploaded_at: 1.day.ago)
    salary = create_settled_card_charge(user:, settled_at: 1.day.ago, charge_event: create(:event, plan_type: Event::Plan::SalaryAccount))

    expect(ledger_items).not_to include(uploaded, salary)
  end

  it "keeps another cardholder's charge off this user's ledger" do
    other = create(:user)
    charge = create_settled_card_charge(user: other, settled_at: 1.day.ago)

    expect(ledger_items).to be_empty
    expect(ledger_items(other)).to contain_exactly(charge)
  end

  it "leaves a charge alone while its cardholder has no ledger yet" do
    user.update_column(:missing_receipts_ledger_id, nil)

    charge = create_settled_card_charge(user:, settled_at: 1.day.ago)

    expect(charge.ledger_mappings.where(on_primary_ledger: false)).to be_empty
    expect(user.card_charges_missing_receipt).to contain_exactly(charge)
  end
end
