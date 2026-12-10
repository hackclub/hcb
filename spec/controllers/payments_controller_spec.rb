# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaymentsController do
  include SessionSupport

  render_views

  describe "GET #new" do
    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }

    before do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      create_session(user, verified: true)
    end

    it "shows the payout/tax steps for a managed payee without recipient-submitted messaging" do
      legal_entity = create(:legal_entity, :business, managing_event: event)
      payee = create(:payee, event:, legal_entity:, display_name: "Managed Co")

      get :new, params: { event_id: event.slug, payee_id: payee.hashid }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Payout method")
      expect(response.body).not_to include("has submitted their payout information")
    end

    it "shows recipient-submitted messaging for a contractor payee" do
      payee = create(:payee, event:, display_name: "Contractor Co")

      get :new, params: { event_id: event.slug, payee_id: payee.hashid }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("has submitted their payout information")
    end

    it "requires a payout method for a managed payee without one" do
      legal_entity = create(:legal_entity, :business, managing_event: event)
      payee = create(:payee, event:, legal_entity:, display_name: "Managed Co")

      get :new, params: { event_id: event.slug, payee_id: payee.hashid }

      expect(response.body).to match(/<input[^>]*required="required"[^>]*name="user\[payout_method_type\]"/)
      expect(response.body).to match(/<input[^>]*required="required"[^>]*name="user\[payout_method_ach_transfer\]\[routing_number\]"/)
      expect(response.body).to match(/<input[^>]*required="required"[^>]*name="user\[payout_method_check\]\[address_line1\]"/)
    end
  end

  describe "GET #show" do
    let(:user) { create(:user) }
    let(:event) { create(:event, :with_positive_balance, organizers: [user]) }

    before do
      create_session(user, verified: true)
    end

    it "links each attempt with a payout to its ledger item" do
      payee = create(:payee, event:)
      payment = create(:payment, payee:)
      ach_transfer = create(:ach_transfer, event:)
      create(:payment_attempt, :ach, payment:, payout: ach_transfer, aasm_state: "under_review")

      get :show, params: { id: payment.to_param }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(ledger_item_path(ach_transfer.reload.ledger_item))
      expect(response.body).not_to include(hcb_code_path(ach_transfer.local_hcb_code))
    end
  end

  describe "POST #create" do
    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }

    before do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      create_session(user, verified: true)
    end

    it "rejects a payment to a managed payee without a payout method" do
      legal_entity = create(:legal_entity, :business, managing_event: event)
      payee = create(:payee, event:, legal_entity:, display_name: "Managed Co")

      expect {
        post :create, params: {
          event_id: event.slug,
          payment: {
            payee_id: payee.hashid,
            amount: "10.00",
            purpose: "Supplies",
            classification: "general_services",
            file: [fixture_file_upload("receipt.png", "image/png")]
          }
        }
      }.not_to change(Payment, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(flash[:error]).to eq("Please choose a payout method for this payment.")
      expect(legal_entity.reload.default_payout_method).to be_nil
    end

    it "creates a payment without a receipt" do
      legal_entity = create(:legal_entity, :business, managing_event: event)
      payee = create(:payee, event:, legal_entity:, display_name: "Managed Co")
      create(:legal_entity_payout_method, legal_entity:, default: true)
      allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(100_00)
      allow_any_instance_of(Payment).to receive(:create_payment_attempt!)
      allow_any_instance_of(Payment).to receive(:send_initial_email)

      expect {
        post :create, params: {
          event_id: event.slug,
          payment: {
            payee_id: payee.hashid,
            amount: "10.00",
            purpose: "Supplies",
            classification: "general_services"
          }
        }
      }.to change(Payment, :count).by(1)

      expect(Payment.last.receipts).to be_empty
    end
  end
end
