# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillDisbursementTransferTypesTask do
  # Stands in for a disbursement created before transfer types existed.
  def untyped_disbursement
    disbursement = create(:disbursement)
    disbursement.update_column(:transfer_type, nil)
    disbursement
  end

  it "collects only disbursements without a transfer type" do
    untyped = untyped_disbursement
    typed = create(:disbursement, transfer_type: "transfer")

    expect(described_class.collection).to contain_exactly(untyped)
    expect(described_class.collection).not_to include(typed)
  end

  it "marks the disbursement as a transfer" do
    disbursement = untyped_disbursement

    described_class.process(disbursement)

    expect(disbursement.reload).to be_transfer_type_transfer
  end
end
