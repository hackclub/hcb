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
        allow_any_instance_of(Donation).to receive(:canonical_transactions).and_return(double(any?: true, each: nil))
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

        allow_any_instance_of(Donation).to receive(:canonical_transactions).and_return(double(any?: true, each: nil))
        allow(StripeService::Refund).to receive(:create)

        Donation::RefundJob.perform_now(donation, 5_00, admin)

        activity = refunds.sole
        expect(activity.owner).to eq(admin)
        expect(activity.parameters).to eq(amount_cents: 5_00)
      end
    end
  end


  describe "GET receipt" do
    render_views

    let(:event) { create(:event) }
    let(:user) { create(:user) }
    let(:donation) { create(:donation, event:, aasm_state: "in_transit") }

    before do
      stub_donation_payment_intent_creation
      create_session(user, verified: true)
      allow(CloudflareBrowserRun).to receive(:pdf).and_return("%PDF-1.4")
    end

    it "routes to the receipt rather than the public payment page" do
      expect(get: receipt_donation_path(donation, format: :pdf)).to route_to(
        controller: "donations", action: "receipt", id: donation.to_param, format: "pdf"
      )
    end

    it "lets a manager download a PDF" do
      create(:organizer_position, user:, event:, role: :manager)

      get :receipt, params: { id: donation.hashid }, format: :pdf

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/pdf")
      expect(response.headers["Content-Disposition"]).to include("attachment", donation.public_id)
      expect(response.body).to eq("%PDF-1.4")
    end

    it "lets an admin download a deposited donation's receipt" do
      user.update!(access_level: :admin)
      donation.update!(aasm_state: "deposited")

      get :receipt, params: { id: donation.hashid }, format: :pdf

      expect(response).to have_http_status(:ok)
      expect(response.body).to eq("%PDF-1.4")
    end

    [:reader, :member].each do |role|
      it "denies #{role}s access" do
        create(:organizer_position, user:, event:, role:)

        get :receipt, params: { id: donation.hashid }, format: :pdf

        expect(response).to redirect_to(root_path)
      end
    end

    it "denies managers of another organization access" do
      create(:organizer_position, user:, role: :manager)

      get :receipt, params: { id: donation.hashid }, format: :pdf

      expect(response).to redirect_to(root_path)
    end

    %w[pending failed refunded].each do |state|
      it "does not issue receipts for #{state} donations" do
        create(:organizer_position, user:, event:, role: :manager)
        donation.update!(aasm_state: state)

        get :receipt, params: { id: donation.hashid }, format: :pdf

        expect(response).to redirect_to(root_path)
      end
    end
  end
end
