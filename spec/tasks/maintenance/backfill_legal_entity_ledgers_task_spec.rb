# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillLegalEntityLedgersTask do
  it "creates a primary ledger for legal entities without one" do
    legal_entity = create(:legal_entity)
    legal_entity.ledger.destroy!

    expect(described_class.collection).to contain_exactly(legal_entity)

    described_class.process(legal_entity)

    ledger = legal_entity.reload.ledger
    expect(ledger).to be_persisted
    expect(ledger).to be_primary
  end

  it "skips legal entities that already have a ledger" do
    legal_entity = create(:legal_entity)

    expect(described_class.collection).not_to include(legal_entity)
    expect { described_class.process(legal_entity) }.not_to change(Ledger, :count)
  end
end
