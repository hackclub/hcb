# frozen_string_literal: true

require "rails_helper"

RSpec.describe PendingEventMappingEngine::Settle::Stripe do
  let(:rpst) { create(:raw_pending_stripe_transaction, amount_cents: -1_000) }
  let!(:cpt) { create(:canonical_pending_transaction, raw_pending_stripe_transaction: rpst, amount_cents: -1_000) }

  def capture!
    rst = create(:raw_stripe_transaction, amount_cents: -1_000, stripe_authorization_id: rpst.stripe_transaction_id)
    ht = create(:hashed_transaction, raw_stripe_transaction: rst)
    create(:canonical_transaction, amount_cents: -1_000, hashed_transactions: [ht])
  end

  it "settles a pending card charge once it's captured" do
    ct = capture!

    described_class.new.run

    expect(cpt.reload).to be_settled
    expect(cpt.canonical_transactions).to contain_exactly(ct)
  end

  it "settles a declined card charge that the merchant captured after it expired" do
    cpt.decline!
    ct = capture!

    described_class.new.run

    cpt.reload
    expect(cpt).to be_settled
    expect(cpt).not_to be_declined
    expect(cpt.canonical_transactions).to contain_exactly(ct)
  end

  it "leaves a declined card charge alone when there was no capture" do
    cpt.decline!

    described_class.new.run

    cpt.reload
    expect(cpt).to be_declined
    expect(cpt).not_to be_settled
  end
end
