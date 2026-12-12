# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillPersonalTransactionInvoiceCategoriesTask do
  include_context "card locking charges"

  let(:charge) { create_settled_card_charge(user:, settled_at: 3.days.ago) }
  let(:invoice) { create(:invoice) }
  let(:personal_transaction) { PersonalTransaction.create!(ledger_item: charge, reporter: user, invoice:) }
  let(:raw_pending_invoice_transaction) { create(:raw_pending_invoice_transaction, invoice_transaction_id: invoice.id) }
  let(:pending) { create(:canonical_pending_transaction, raw_pending_invoice_transaction:, category_slug: "donations") }
  # In production the grouping engine files the Stripe payout under the
  # invoice's HCB code; the factory's after-create recomputes it, so set it after.
  let(:settled) { create(:canonical_transaction, category_slug: "donations").tap { |ct| ct.update_column(:hcb_code, invoice.hcb_code) } }

  # The invoice factory would otherwise create a Stripe customer for its sponsor.
  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    personal_transaction
    pending
    settled
  end

  it "collects every personal transaction" do
    expect(described_class.collection).to contain_exactly(personal_transaction)
  end

  it "recategorizes the invoice's transactions to the repaid charge's category" do
    TransactionCategoryService.new(model: charge.canonical_transactions.sole).set!(slug: "food-fun")

    described_class.process(personal_transaction)

    expect(pending.reload.category.slug).to eq("food-fun")
    expect(settled.reload.category.slug).to eq("food-fun")
    expect(settled.category_mapping.assignment_strategy).to eq("automatic")
  end

  it "uncategorizes the invoice's transactions when the repaid charge has no category" do
    described_class.process(personal_transaction)

    expect(pending.reload.category).to be_nil
    expect(settled.reload.category).to be_nil
  end

  it "keeps a category a user set on the invoice by hand" do
    TransactionCategoryService.new(model: charge.canonical_transactions.sole).set!(slug: "food-fun")
    TransactionCategoryService.new(model: settled).set!(slug: "rent", assignment_strategy: "manual")

    described_class.process(personal_transaction)

    expect(pending.reload.category.slug).to eq("food-fun")
    expect(settled.reload.category.slug).to eq("rent")
  end
end
