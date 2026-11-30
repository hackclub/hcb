# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillWiseTransferLedgersTask do
  let(:event) { create(:event, :with_positive_balance) }

  def create_transfer
    WiseTransfer.create!(
      event:,
      user: create(:user),
      amount_cents: 100_00,
      currency: "GBP",
      recipient_country: "GB",
      recipient_name: "Recipient",
      recipient_email: "recipient@example.com",
      payment_for: "Speaker fee",
      # Set so the after_create hook skips generate_quote!, which would
      # otherwise reach for a live exchange rate.
      quoted_usd_amount_cents: 130_00,
      usd_amount_cents: 130_00
    )
  end

  def backfill
    described_class.new.collection.find_each { |transfer| described_class.new.process(transfer) }
  end

  it "collects only Wise transfers missing a ledger" do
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
