# frozen_string_literal: true

require "rails_helper"

RSpec.describe OneTimeJobs::BackfillCategoryOnPendingBankFees do
  it "categorizes uncategorized pending bank fees as fiscal sponsorship fees" do
    cpt = create(:canonical_pending_transaction, raw_pending_bank_fee_transaction: create(:raw_pending_bank_fee_transaction))

    described_class.perform_now

    expect(cpt.reload.category.slug).to eq("fiscal-sponsorship-fees")
  end

  it "leaves manually categorized pending bank fees alone" do
    cpt = create(:canonical_pending_transaction, raw_pending_bank_fee_transaction: create(:raw_pending_bank_fee_transaction))
    TransactionCategoryService.new(model: cpt).set!(slug: "finance", assignment_strategy: "manual")

    described_class.perform_now

    expect(cpt.reload.category.slug).to eq("finance")
  end

  it "doesn't touch pending transactions that aren't bank fees" do
    cpt = create(:canonical_pending_transaction)

    described_class.perform_now

    expect(cpt.reload.category).to be_nil
  end
end
