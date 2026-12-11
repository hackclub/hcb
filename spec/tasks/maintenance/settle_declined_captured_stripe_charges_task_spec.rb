# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::SettleDeclinedCapturedStripeChargesTask do
  # An expired authorization's amount drops to 0 on Stripe, and the pending
  # import copies that onto the pending transaction before it is declined.
  def pending_card_charge(declined:)
    rpst = create(:raw_pending_stripe_transaction, amount_cents: declined ? 0 : -1_000)
    cpt = create(:canonical_pending_transaction, raw_pending_stripe_transaction: rpst, amount_cents: rpst.amount_cents)
    cpt.decline! if declined
    cpt
  end

  def capture!(cpt)
    rst = create(:raw_stripe_transaction, amount_cents: -1_000, stripe_authorization_id: cpt.raw_pending_stripe_transaction.stripe_transaction_id)
    ht = create(:hashed_transaction, raw_stripe_transaction: rst)
    create(:canonical_transaction, amount_cents: -1_000, hashed_transactions: [ht])
  end

  it "collects declined card charges that were captured" do
    declined_and_captured = pending_card_charge(declined: true).tap { |cpt| capture!(cpt) }
    declined_only = pending_card_charge(declined: true)
    pending_and_captured = pending_card_charge(declined: false).tap { |cpt| capture!(cpt) }

    expect(described_class.collection).to contain_exactly(declined_and_captured)
    expect(described_class.collection).not_to include(declined_only, pending_and_captured)
  end

  it "settles the charge and removes the decline without emailing the cardholder" do
    cpt = pending_card_charge(declined: true)
    ct = capture!(cpt)

    expect { described_class.process(cpt) }.not_to have_enqueued_mail(CanonicalPendingTransactionMailer, :notify_settled)

    cpt.reload
    expect(cpt).to be_settled
    expect(cpt).not_to be_declined
    expect(cpt.canonical_transactions).to contain_exactly(ct)
    expect(ct.reload.ledger_item).to eq(cpt.ledger_item)
    expect(described_class.collection).to be_empty
  end
end
