# frozen_string_literal: true

require "rails_helper"

RSpec.describe PersonalTransaction, type: :model do
  include_context "card locking charges"

  let(:now) { Time.zone.parse("2026-10-10 12:00:00") }

  before { travel_to(now) }

  describe "after_create" do
    it "marks the ledger item's receipt no/lost, materializing card-locking state and syncing the HCB code" do
      charge = create_settled_card_charge(user:, settled_at: 12.days.ago)
      charge.update!(receipt_due_at: 12.days.ago + 7.days)
      # invoice passed explicitly (as the backfill task does) so send_invoice
      # never runs and this doesn't touch InvoiceService::Create/Stripe.
      expect_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
      invoice = create(:invoice)

      PersonalTransaction.create!(ledger_item: charge, reporter: user, invoice:)

      expect(charge.reload.marked_no_or_lost_receipt_at).to be_within(1.second).of(now)
      expect(Ledger::Item.receipt_overdue(now)).not_to include(charge)
      expect(charge.hcb_code.reload.marked_no_or_lost_receipt_at).to be_within(1.second).of(now)
    end
  end

  describe "validations and .eligible?" do
    let(:charge) { create_settled_card_charge(user:, settled_at: 1.day.ago, amount_cents: -50_00) }

    it "is eligible for a settled unrepaid card charge of $1 or more" do
      expect(described_class.eligible?(charge)).to be true
    end

    it "rejects a card charge that already has a live repayment" do
      disbursement = create(:disbursement, event: charge.primary_ledger.event)
      disbursement.build_repayment(repaid_ledger_item: charge, amount_cents: 20_00).save!(validate: false)

      expect(described_class.eligible?(charge)).to be false

      pt = described_class.new(ledger_item: charge, reporter: user)
      expect(pt).not_to be_valid
      expect(pt.errors[:base]).to include("This transaction already has a repayment.")
    end

    it "still allows a card charge whose only repayment was rejected" do
      disbursement = create(:disbursement, event: charge.primary_ledger.event, aasm_state: "rejected")
      disbursement.build_repayment(repaid_ledger_item: charge, amount_cents: 20_00).save!(validate: false)

      expect(described_class.eligible?(charge)).to be true
    end

    it "rejects a declined card charge" do
      charge.update!(status: :declined)

      expect(described_class.eligible?(charge)).to be false

      pt = described_class.new(ledger_item: charge, reporter: user)
      expect(pt).not_to be_valid
      expect(pt.errors[:base]).to include("Invoices can only be generated for pending or settled charges.")
    end
  end
end
