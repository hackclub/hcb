# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillWireUsdEstimatesTask do
  let_it_be(:event) { create(:event, :with_positive_balance) }

  before { allow(ColumnService).to receive(:get).and_return("country_code" => "DE") }

  def create_old_wire(currency:, transaction: nil)
    create(:wire, event:, currency:, amount_cents: 600_00).tap do |wire|
      wire.canonical_pending_transaction.update_columns(hcb_code: nil) unless transaction == :pending
      create(:canonical_transaction, amount_cents: -700_00).update_columns(hcb_code: wire.hcb_code) if transaction == :settled
      wire.update_columns(usd_amount_cents_estimate: nil)
    end
  end

  it "only collects wires in another currency with no transaction and no estimate" do
    wire = create_old_wire(currency: "GBP")
    create_old_wire(currency: "USD")
    create_old_wire(currency: "GBP", transaction: :pending)
    create_old_wire(currency: "GBP", transaction: :settled)
    create_old_wire(currency: "GBP").update_columns(usd_amount_cents_estimate: 1_00)

    expect(described_class.collection).to contain_exactly(wire)
  end

  it "stores the converted amount, leaving nothing to collect" do
    wire = create_old_wire(currency: "GBP")
    updated_at = wire.reload.updated_at

    described_class.process(wire)

    expect(wire.reload.usd_amount_cents_estimate).to eq(MoneyService.convert_to_usd(600_00, "GBP"))
    expect(wire.updated_at).to eq(updated_at)
    expect(described_class.collection).to be_empty
  end
end
