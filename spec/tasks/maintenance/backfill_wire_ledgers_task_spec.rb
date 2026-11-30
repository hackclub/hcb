# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillWireLedgersTask do
  let(:event) { create(:event, :with_positive_balance) }

  def create_transfer
    # A wire looks up its bank's country from the BIC on Column.
    stub_request(:get, /api\.column\.com\/institutions\//)
      .to_return(status: 200, body: '{"country_code": "DE"}', headers: { "Content-Type" => "application/json" })
    create(:wire, event:)
  end

  def backfill
    described_class.new.collection.find_each { |transfer| described_class.new.process(transfer) }
  end

  it "collects only wires missing a ledger" do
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
