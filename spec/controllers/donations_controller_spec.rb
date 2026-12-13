# frozen_string_literal: true

require "rails_helper"

describe DonationsController do
  include DonationSupport
  include SessionSupport

  describe "refund" do
    around { |example| PublicActivity.with_tracking { example.run } }

    let(:admin) { create(:user, :make_admin) }
    let(:donation) { create(:donation, aasm_state: "deposited") }

    def refunds = PublicActivity::Activity.where(trackable: donation, key: "donation.refunded")

    before do
      stub_donation_payment_intent_creation
      create(:ledger_item, linked_object: donation)
      create_session(admin, verified: true)
    end

    context "when the donation has settled" do
      before do
        allow_any_instance_of(Donation).to receive_messages(canonical_transactions: double(any?: true, each: nil), canonical_pending_transactions: CanonicalPendingTransaction.none)
        allow(StripeService::Refund).to receive(:create)
      end

      it "logs one refund owned by the admin, with the amount refunded" do
        post :refund, params: { id: donation.id, amount: "5.00" }

        expect(donation.reload).to be_refunded
        activity = refunds.sole
        expect(activity.owner).to eq(admin)
        expect(activity.parameters).to eq(amount_cents: 5_00)
      end

      it "doesn't log the refund if Stripe rejects it" do
        allow(StripeService::Refund).to receive(:create).and_raise(Stripe::InvalidRequestError.new("nope", nil))

        expect { post :refund, params: { id: donation.id, amount: "5.00" } }.to raise_error(Stripe::InvalidRequestError)

        expect(donation.reload).not_to be_refunded
        expect(refunds).to be_empty
      end
    end

    context "when the donation hasn't settled" do
      it "credits the admin when the queued refund runs" do
        expect { post :refund, params: { id: donation.id, amount: "5.00" } }
          .to have_enqueued_job(Donation::RefundJob).with(donation, 5_00, admin)

        allow_any_instance_of(Donation).to receive_messages(canonical_transactions: double(any?: true, each: nil), canonical_pending_transactions: CanonicalPendingTransaction.none)
        allow(StripeService::Refund).to receive(:create)

        Donation::RefundJob.perform_now(donation, 5_00, admin)

        activity = refunds.sole
        expect(activity.owner).to eq(admin)
        expect(activity.parameters).to eq(amount_cents: 5_00)
      end
    end
  end

end
