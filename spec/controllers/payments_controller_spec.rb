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

    context "when a managed payee already has an ACH payout method" do
      let(:event) { create(:event, :with_positive_balance, organizers: [user]) }
      let(:legal_entity) { create(:legal_entity, :business, managing_event: event) }
      let(:payee) { create(:payee, event:, legal_entity:, display_name: "Managed Co") }
      let!(:existing) do
        legal_entity.payout_methods.create!(
          default: true,
          details: LegalEntity::PayoutMethod::AchTransfer.new(account_number: "12345678", routing_number: "021000021")
        )
      end

      def submit(ach_attrs)
        post :create, params: {
          event_id: event.slug,
          payment: {
            payee_id: payee.hashid,
            amount: "10.00",
            purpose: "Supplies",
            classification: "general_services",
            file: [fixture_file_upload("receipt.png", "image/png")]
          },
          user: {
            payout_method_type: "LegalEntity::PayoutMethod::AchTransfer",
            payout_method_ach_transfer: ach_attrs
          }
        }
      end

      it "saves a new recipient name even though the numbers come back masked" do
        expect {
          submit(account_number: "••••5678", routing_number: "•••••0021", recipient_name: "Managed Co LLC")
        }.to change(Payment, :count).by(1)

        details = legal_entity.reload.default_payout_method.details
        expect(details.recipient_name).to eq("Managed Co LLC")
        expect(details.account_number).to eq("12345678")
        expect(details.routing_number).to eq("021000021")
        expect(existing.reload.archived).to be(true)
      end

      it "leaves the payout method alone when nothing changed" do
        expect {
          submit(account_number: "••••5678", routing_number: "•••••0021", recipient_name: "")
        }.to change(Payment, :count).by(1)

        expect(legal_entity.reload.default_payout_method).to eq(existing)
        expect(existing.reload.archived).to be(false)
      end
    end
  end
end
