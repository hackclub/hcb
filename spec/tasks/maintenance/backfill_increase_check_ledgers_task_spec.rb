# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillIncreaseCheckLedgersTask do
  let(:event) { create(:event, :with_positive_balance) }

  def create_transfer
    IncreaseCheck.create!(
      event:,
      amount: 10_00,
      memo: "Venue deposit",
      payment_for: "Venue deposit",
      recipient_name: "Recipient",
      recipient_email: "recipient@example.com",
      address_line1: "1 Main St",
      address_city: "City",
      address_state: "CA",
      address_zip: "94000"
    )
  end

  def backfill
    described_class.new.collection.find_each { |transfer| described_class.new.process(transfer) }
  end

  it "collects only checks missing a ledger" do
    missing = create_transfer.tap { |transfer| transfer.update_columns(ledger_id: nil) }
    filled = create_transfer

    ids = described_class.new.collection.ids

    expect(ids).to include(missing.id)
    expect(ids).not_to include(filled.id)
  end

  it "fills the event's ledger" do
    transfer = create_transfer.tap { |t| t.update_columns(ledger_id: nil) }

    backfill

    expect(transfer.reload.ledger).to eq(event.ledger)
  end
end
