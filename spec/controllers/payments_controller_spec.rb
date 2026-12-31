# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaymentsController do
  include SessionSupport

  render_views

  describe "GET #new" do
    let_it_be(:user) { create(:user) }
    let_it_be(:event) { create(:event, organizers: [user]) }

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
    let_it_be(:user) { create(:user) }
    let_it_be(:event) { create(:event, :with_positive_balance, organizers: [user]) }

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
    let_it_be(:user) { create(:user) }
    let_it_be(:event) { create(:event, organizers: [user]) }

    before do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      create_session(user, verified: true)
    end

    it "refuses a payment from a frozen org" do
      event.update!(financially_frozen: true)
      payee = create(:payee, event:)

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

  describe "GET #show" do
    # The payment, its wire and its comment are built once for the group and
    # found again in each example; each example adds its own rejected attempt
    # and comments and signs in its own viewer.
    let_it_be(:organizer) { create(:user) }
    let_it_be(:event) { create(:event, :with_positive_balance, organizers: [organizer]) }
    let_it_be(:legal_entity) { create(:legal_entity, :business) }
    let_it_be(:payee) { create(:payee, event:, legal_entity:) }
    let_it_be(:payee_user) { create(:user) }

    let_it_be(:payment) { create(:payment, :rejected, payee:) }
    let_it_be(:wire) do
      stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "DE" })
      create(:wire, account_number: "DE89370400440532013000", event:)
    end
    let_it_be(:payment_comment) { "Your payment is on its way" }
    let(:payout_commentable) { HcbCode.find_by!(hcb_code: wire.hcb_code).then { |hcb_code| hcb_code.ledger_item || hcb_code } }

    before_all do
      create(:legal_entity_user, legal_entity:, user: payee_user)
      payment.comments.create!(content: payment_comment, user: create(:user))
    end

    before do
      stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "DE" })
      # Per example: the attempt factory stubs `create_transfer!`, which rspec-mocks allows only inside an example.
      create(:payment_attempt, :wire, payment:, payout: wire, aasm_state: "rejected", payout_method: create(:legal_entity_payout_method_wire, details: build(:wire_payout_method_details, account_number: "DE89370400440532013000", bic_code: "DEUTDEDB", recipient_country: :DE, address_city: "Berlin", address_postal_code: "10115", address_state: "Berlin")))
      create_session(payee_user, verified: true)
    end

    it "shows comments on the payment to the payee" do
      get :show, params: { id: payment.hashid }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(payment_comment)
    end

    it "does not show the payee comments attached to the payout hcb_code" do
      payout_commentable.comments.create!(content: "wire hcb code comment", user: create(:user))

      get :show, params: { id: payment.hashid }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("wire hcb code comment")
    end

    it "shows the organization comments from every payout alongside the payment's" do
      payout_commentable.comments.create!(content: "wire hcb code comment", user: create(:user))
      create_session(organizer, verified: true)

      get :show, params: { id: payment.hashid }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(payment_comment, "wire hcb code comment")
      expect(response.body).to include("visible to #{ERB::Util.h(payee.display_name)}", "only visible to #{ERB::Util.h(event.name)}")
    end

    context "with a comment on the payout's ledger item" do
      before do
        hcb_code = HcbCode.find_by!(hcb_code: wire.hcb_code)
        item = hcb_code.ledger_item || create(:ledger_item, linked_object: wire).tap { |i| hcb_code.update!(ledger_item: i) }
        create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: item) unless item.primary_ledger
        item.comments.create!(content: "wire ledger item comment", user: create(:user))
      end

      it "shows it to the organization" do
        create_session(organizer, verified: true)

        get :show, params: { id: payment.hashid }

        expect(response.body).to include("wire ledger item comment", "only visible to #{ERB::Util.h(event.name)}")
      end

      it "does not show it to the payee" do
        get :show, params: { id: payment.hashid }

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("wire ledger item comment")
      end
    end

    context "with an edited comment on the payout", versioning: true do
      let!(:comment) do
        payout_commentable.comments.create!(content: "hold future invoices", user: create(:user)).tap do |comment|
          comment.update!(content: "all clear")
        end
      end

      def page_text = Nokogiri::HTML5(response.body).text

      it "shows its edit history to the organization" do
        create_session(organizer, verified: true)

        get :show, params: { id: payment.hashid }

        expect(response.body).to include("comment-modal-#{comment.hashid}")
        expect(page_text).to include("hold future invoices", "all clear")
      end

      it "does not show its edit history to the payee" do
        get :show, params: { id: payment.hashid }

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("comment-modal-#{comment.hashid}")
        expect(page_text).not_to include("hold future invoices")
        expect(page_text).not_to include("all clear")
      end
    end
  end
end
