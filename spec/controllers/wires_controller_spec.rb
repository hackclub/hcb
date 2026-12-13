# frozen_string_literal: true

require "rails_helper"

RSpec.describe WiresController do
  include SessionSupport

  describe "create" do
    render_views

    def wire_params
      {
        memo: "Test Wire",
        amount: "500",
        payment_for: "Snacks",
        recipient_name: "Orpheus",
        recipient_email: "orpheus@example.com",
        account_number: "123456789",
        bic_code: "NOSCCATT",
        recipient_country: "CA",
        currency: "USD",
        address_line1: "1 Main Street",
        address_city: "Ottawa",
        address_postal_code: "K1A 0A6",
        address_state: "Ontario",
      }
    end

    it "creates a new wire" do
      user = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)

      create_session(user, verified: true)

      stub_request(:get, "https://api.column.com/institutions/NOSCCATT")
        .to_return_json(
          status: 200,
          body: { country_code: "CA" }
        )

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          wire: wire_params,
        }
      )

      wire = event.wires.sole
      expect(response).to redirect_to(hcb_code_path(wire.local_hcb_code))

      expect(wire.memo).to eq("Test Wire")
      expect(wire.amount_cents).to eq(500_00)
      expect(wire.payment_for).to eq("Snacks")
      expect(wire.recipient_name).to eq("Orpheus")
      expect(wire.recipient_email).to eq("orpheus@example.com")
      expect(wire.account_number).to eq("123456789")
      expect(wire.bic_code).to eq("NOSCCATT")
      expect(wire.recipient_country).to eq("CA")
      expect(wire.currency).to eq("USD")
      expect(wire.address_line1).to eq("1 Main Street")
      expect(wire.address_city).to eq("Ottawa")
      expect(wire.address_postal_code).to eq("K1A 0A6")
      expect(wire.address_state).to eq("Ontario")
    end

    it "requires sudo mode" do
      user = create(:user)
      Flipper.enable(:sudo_mode_2015_07_21, user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)

      create_session(user, verified: true)

      travel(3.hours)

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          wire: {
            **wire_params,
            amount: "500.01",
          }
        }
      )

      expect(event.wires).to be_empty
      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to include("Confirm Access")

      stub_request(:get, "https://api.column.com/institutions/NOSCCATT")
        .to_return_json(
          status: 200,
          body: { country_code: "CA" }
        )

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          wire: {
            **wire_params,
            amount: "500.01",
          },
          _sudo: {
            submit_method: "email",
            login_code: user.login_codes.last.code,
            login_id: user.logins.last.hashid,
          }
        },
      )

      wire = event.wires.sole
      expect(response).to redirect_to(hcb_code_path(wire.local_hcb_code))
      expect(wire.memo).to eq("Test Wire")
      expect(wire.amount_cents).to eq(500_01)
    end
  end

  describe "send_wire" do
    let(:admin) { create(:user, :make_admin) }
    let(:event) { create(:event, :with_positive_balance) }

    def create_wire(amount_cents:)
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
      create(:wire, :pending, event:, amount_cents:, user: admin)
    end

    before do
      create(:event, id: EventMappingEngine::EventIds::HACK_CLUB_BANK)
      allow_any_instance_of(GovernanceService::Admin::Transfer::Approval).to receive(:ensure_may_approve!)
      create_session(admin, verified: true)
    end

    it "charges the fee as a disbursement to HCB Operations with a comment linking to the wire" do
      wire = create_wire(amount_cents: 100_00)
      expect_any_instance_of(Wire).to receive(:send_wire!).with(small_wire_fee_charged: true)

      post(:send_wire, params: { id: wire.id, fee_decision: "charge" })

      expect(response).to redirect_to(wire_process_admin_path(wire))
      expect(flash[:success]).to eq("Thanks for approving that wire.")

      disbursement = Disbursement.sole
      expect(disbursement.source_event).to eq(event)
      expect(disbursement.destination_event.id).to eq(EventMappingEngine::EventIds::HACK_CLUB_BANK)
      expect(disbursement.amount).to eq(25_00)
      expect(disbursement.transfer_type).to eq("transfer")
      expect(disbursement.source_transaction_category.slug).to eq("internal-transfer")
      expect(disbursement.destination_transaction_category.slug).to eq("internal-transfer")

      comment = disbursement.comments.sole
      expect(comment.user).to eq(admin)
      expect(comment.content).to include(ledger_item_url(wire.reload_ledger_item))
    end

    it "doesn't charge the fee again when the form is submitted twice" do
      wire = create_wire(amount_cents: 100_00)
      allow_any_instance_of(Wire).to receive(:send_wire!) { |w| w.update!(aasm_state: "approved") }

      post(:send_wire, params: { id: wire.id, fee_decision: "charge" })
      post(:send_wire, params: { id: wire.id, fee_decision: "charge" })

      expect(flash[:error]).to eq("This wire has already been processed.")
      expect(Disbursement.count).to eq(1)
    end

    it "sends the wire without a fee and leaves an admin comment when ops waives it" do
      wire = create_wire(amount_cents: 100_00)
      expect_any_instance_of(Wire).to receive(:send_wire!).with(small_wire_fee_charged: false)

      post(:send_wire, params: { id: wire.id, fee_decision: "waive" })

      expect(flash[:success]).to eq("Thanks for approving that wire.")
      expect(Disbursement.count).to eq(0)
      comment = wire.local_hcb_code.comments.sole
      expect(comment).to be_admin_only
      expect(comment.content).to include("Made an exception")
    end

    it "asks for a fee choice before recording an approval attempt" do
      wire = create_wire(amount_cents: 100_00)
      expect_any_instance_of(GovernanceService::Admin::Transfer::Approval).not_to receive(:ensure_may_approve!)
      expect_any_instance_of(Wire).not_to receive(:send_wire!)

      post(:send_wire, params: { id: wire.id })

      expect(flash[:error]).to eq("Choose whether to charge #{event.name} the $25.00 fee for this wire.")
      expect(wire.reload).to be_pending
    end

    it "refuses a forced charge on a wire of at least $500" do
      wire = create_wire(amount_cents: 500_00)
      expect_any_instance_of(Wire).not_to receive(:send_wire!)

      post(:send_wire, params: { id: wire.id, fee_decision: "charge" })

      expect(flash[:error]).to eq("This wire wasn't sent: it's at least $500.00, so there's no fee. Reload the page and try again.")
      expect(Disbursement.count).to eq(0)
    end

    it "sends a wire of at least $500 without a fee choice" do
      wire = create_wire(amount_cents: 500_00)
      expect_any_instance_of(Wire).to receive(:send_wire!).with(small_wire_fee_charged: false)

      post(:send_wire, params: { id: wire.id })

      expect(flash[:success]).to eq("Thanks for approving that wire.")
      expect(Disbursement.count).to eq(0)
    end

    context "when the organization's fee is waived" do
      before { allow_any_instance_of(Event).to receive(:wire_fee_waived?).and_return(true) }

      it "sends a small wire without a fee choice" do
        wire = create_wire(amount_cents: 100_00)
        expect_any_instance_of(Wire).to receive(:send_wire!).with(small_wire_fee_charged: false)

        post(:send_wire, params: { id: wire.id })

        expect(flash[:success]).to eq("Thanks for approving that wire.")
        expect(Disbursement.count).to eq(0)
      end

      it "refuses a forced charge" do
        wire = create_wire(amount_cents: 100_00)
        expect_any_instance_of(Wire).not_to receive(:send_wire!)

        post(:send_wire, params: { id: wire.id, fee_decision: "charge" })

        expect(flash[:error]).to eq("This wire wasn't sent: #{event.name}'s fee is waived. Reload the page and try again.")
        expect(Disbursement.count).to eq(0)
      end
    end

    it "rolls the fee back when sending the wire fails" do
      wire = create_wire(amount_cents: 100_00)
      allow_any_instance_of(Wire).to receive(:send_wire!).and_raise(ArgumentError, "Column is down")

      post(:send_wire, params: { id: wire.id, fee_decision: "charge" })

      expect(flash[:error]).to eq("Column is down")
      expect(Disbursement.count).to eq(0)
      expect(wire.reload).to be_pending
    end

    context "with a reimbursement wire" do
      let!(:clearinghouse) { create(:event, :with_positive_balance, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING) }
      let(:report_event) { create(:event, :with_positive_balance) }

      before do
        stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
          .to_return_json(status: 200, body: { country_code: "DE" })
        allow_any_instance_of(Event).to receive(:wire_fee_waived?).and_return(false)
      end

      # Its fee was decided when the report was approved
      it "refuses to charge the fee again" do
        wire = create(:wire, :pending, event: clearinghouse, amount_cents: 100_00, user: admin)
        report = create(:reimbursement_report, event: report_event)
        Reimbursement::PayoutHolding.create!(report:, amount_cents: 100_00, aasm_state: :sent, wire:)
        expect_any_instance_of(Wire).not_to receive(:send_wire!)

        post(:send_wire, params: { id: wire.id, fee_decision: "charge" })

        expect(flash[:error]).to eq("This wire wasn't sent: its fee is decided when the reimbursement report is approved. Reload the page and try again.")
        expect(Disbursement.count).to eq(0)
      end

      it "sends without asking about the fee" do
        wire = create(:wire, :pending, event: clearinghouse, amount_cents: 100_00, user: admin)
        report = create(:reimbursement_report, event: report_event)
        Reimbursement::PayoutHolding.create!(report:, amount_cents: 100_00, aasm_state: :sent, wire:)
        expect_any_instance_of(Wire).to receive(:send_wire!).with(small_wire_fee_charged: false)

        post(:send_wire, params: { id: wire.id })

        expect(flash[:success]).to eq("Thanks for approving that wire.")
        expect(Disbursement.count).to eq(0)
      end

      it "refuses to charge the fee on a clearinghouse wire without a payout holding" do
        wire = create(:wire, :pending, event: clearinghouse, amount_cents: 100_00, user: admin)
        expect_any_instance_of(Wire).not_to receive(:send_wire!)

        post(:send_wire, params: { id: wire.id, fee_decision: "charge" })

        expect(flash[:error]).to eq("This wire wasn't sent: its fee is decided when the reimbursement report is approved. Reload the page and try again.")
        expect(Disbursement.count).to eq(0)
        expect(wire.reload).to be_pending
      end
    end
  end

  describe "track" do
    render_views

    let(:uetr) { "eb6305c9-1f7f-49de-aed0-16487c27b42d" }
    let!(:wire) do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
      create(:wire, :approved, event: create(:event, :with_positive_balance), column_id: "iwire_123", uetr:)
    end

    it "shows tracking to anyone with the signed link" do
      expect(ColumnService).to receive(:get)
        .with("/transfers/international-wire/#{uetr}/tracking")
        .and_return({ "uetr" => uetr, "transfer_status" => "completed" })

      get(:track, params: { id: wire.hashid, s: wire.signed_id(purpose: :tracking) })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Delivered")
    end

    it "refuses an expired link" do
      link = Rack::Utils.parse_query(URI(wire.tracking_url).query)["s"]
      expect(ColumnService).not_to receive(:get)

      travel(Wire::TRACKING_LINK_EXPIRY + 1.day) do
        get(:track, params: { id: wire.hashid, s: link })
      end

      expect(response).to redirect_to(/\/users\/auth/)
    end

    it "refuses a link signed for another purpose" do
      expect(ColumnService).not_to receive(:get)

      get(:track, params: { id: wire.hashid, s: wire.signed_id(purpose: :something_else) })

      expect(response).to redirect_to(/\/users\/auth/)
    end

    it "refuses a signed-in user who isn't the recipient" do
      create_session(create(:user), verified: true)
      expect(ColumnService).not_to receive(:get)

      get(:track, params: { id: wire.hashid })

      expect(response).to redirect_to(root_path)
    end

    it "lets the reimbursement recipient view it without the link" do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      report = create(:reimbursement_report)
      Reimbursement::PayoutHolding.new(report:, wire:, amount_cents: wire.amount_cents).save!(validate: false)
      create_session(report.user, verified: true)
      allow(ColumnService).to receive(:get).and_return({})

      get(:track, params: { id: wire.hashid })

      expect(response).to have_http_status(:ok)
    end
  end

  context "as a non-admin auditor" do
    let(:wire) do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
      create(:wire, :pending, event: create(:event, :with_positive_balance))
    end

    before { create_session(create(:user, :make_auditor), verified: true) }

    it "refuses to send a wire" do
      expect_any_instance_of(Wire).not_to receive(:send_wire!)

      post(:send_wire, params: { id: wire.id })

      expect(response).to redirect_to(wire_process_admin_path(wire))
      expect(flash[:error]).to include("send_wire?")
      expect(wire.reload).to be_pending
    end

    it "refuses to reject a wire" do
      post(:reject, params: { id: wire.id, comment: "Nope" })

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(wire.reload).to be_pending
      expect(wire.local_hcb_code.comments).to be_empty
    end

    it "refuses to edit a wire" do
      patch(:update, params: { id: wire.id, wire: { recipient_name: "Someone Else" } })

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(wire.reload.recipient_name).not_to eq("Someone Else")
    end
  end
end
