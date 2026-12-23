# frozen_string_literal: true

require "rails_helper"

RSpec.describe WiresController do
  include SessionSupport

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

  describe "create" do
    render_views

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
            login_code: last_emailed_login_code,
            login_id: user.logins.last.hashid,
          }
        },
      )

      wire = event.wires.sole
      expect(response).to redirect_to(hcb_code_path(wire.local_hcb_code))
      expect(wire.memo).to eq("Test Wire")
      expect(wire.amount_cents).to eq(500_01)
    end

    context "with a foreign currency and no sudo mode" do
      let(:user) { create(:user) }
      let(:event) { create(:event, :with_positive_balance) }

      before do
        Flipper.enable(:sudo_mode_2015_07_21, user)
        create(:organizer_position, user:, event:)
        create_session(user, verified: true)
        travel(3.hours)
        stub_request(:get, "https://api.column.com/institutions/NOSCCATT")
          .to_return_json(status: 200, body: { country_code: "CA" })
      end

      def create_wire(**attributes)
        post(:create, params: { event_id: event.friendly_id, wire: { **wire_params, **attributes } })
      end

      it "requires sudo mode when the amount is worth more than the threshold in USD" do
        create_wire(amount: "499.99", currency: "GBP") # about $673

        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to include("Confirm Access")
        expect(event.wires).to be_empty
      end

      it "doesn't require sudo mode when the amount is worth less than the threshold in USD, and converts it once" do
        Flipper.enable(:exempt_from_wire_minimum, event)
        expect(MoneyService).to receive(:convert_to_usd).with(600_00, "AUD").once.and_call_original

        create_wire(amount: "600", currency: "AUD") # about $400

        expect(event.wires.sole.amount_cents).to eq(600_00)
        expect(response).to redirect_to(hcb_code_path(event.wires.sole.local_hcb_code))
      end

      it "converts a currency without cents at the amount entered" do
        Flipper.enable(:exempt_from_wire_minimum, event)
        expect(MoneyService).to receive(:convert_to_usd).with(60_000, "JPY").once.and_return(400_00)

        create_wire(amount: "60000", currency: "JPY")

        expect(event.wires.sole.amount_cents).to eq(60_000)
      end

      it "requires sudo mode for a currency with three decimal places worth more than the threshold" do
        allow(MoneyService).to receive(:convert_to_usd) { |amount_cents, currency| Money.from_cents(amount_cents, currency).amount * 32 } # 1 TND = $0.32

        create_wire(amount: "2000", currency: "TND") # $640

        expect(response).to have_http_status(:unauthorized)
        expect(event.wires).to be_empty
      end

      it "requires sudo mode when the exchange rate can't be fetched" do
        allow(MoneyService).to receive(:convert_to_usd).and_raise(Faraday::ConnectionFailed, "down")

        create_wire(amount: "10", currency: "GBP")

        expect(response).to have_http_status(:unauthorized)
        expect(event.wires).to be_empty
      end
    end
  end

  describe "update" do
    let(:wire) { create(:wire, :pending, event: create(:event, :with_positive_balance), amount_cents: 60_000, currency: "JPY") }

    before do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
      allow(MoneyService).to receive(:convert_to_usd).and_return(500_00)
      create_session(create(:user, :make_admin), verified: true)
    end

    {
      "the amount"                  => [{ amount: "70000" }, 70_000, "JPY"],
      "the amount and the currency" => [{ amount: "700", currency: "USD" }, 700_00, "USD"],
      "only the currency"           => [{ currency: "USD" }, 60_000, "USD"], # the stored cents don't change
    }.each do |change, (attributes, amount_cents, currency)|
      it "changes #{change}" do
        patch(:update, params: { id: wire.id, wire: attributes })

        expect(flash[:success]).to eq("Edited the wire.")
        expect(wire.reload).to have_attributes(amount_cents:, currency:)
      end
    end
  end

  describe "send_wire" do
    it "charges the fee as a disbursement to HCB Operations with a comment linking to the wire" do
      admin = create(:user, :make_admin)
      create(:event, id: EventMappingEngine::EventIds::HACK_CLUB_BANK)
      event = create(:event, :with_positive_balance)
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
      wire = create(:wire, :pending, event:)

      allow_any_instance_of(GovernanceService::Admin::Transfer::Approval).to receive(:ensure_may_approve!)
      allow_any_instance_of(Wire).to receive(:send_wire!)

      create_session(admin, verified: true)

      post(:send_wire, params: { id: wire.id, charge_fee: "1" })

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

    [false, true].each do |sidebar|
      it "#{sidebar ? "returns to the table it was reviewed from" : "redirects to the process screen"} #{sidebar ? "with" : "without"} the sidebar flag" do
        admin = create(:user, :make_admin)
        Flipper.enable(Admin::SidebarLayout::FLAG, admin) if sidebar
        stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
          .to_return_json(status: 200, body: { country_code: "DE" })
        wire = create(:wire, :pending, event: create(:event, :with_positive_balance))

        allow_any_instance_of(GovernanceService::Admin::Transfer::Approval).to receive(:ensure_may_approve!)
        allow_any_instance_of(Wire).to receive(:send_wire!)

        create_session(admin, verified: true)
        request.env["HTTP_REFERER"] = "http://test.host#{wires_admin_index_path}"

        post(:send_wire, params: { id: wire.id })

        expect(response).to redirect_to(sidebar ? wires_admin_index_path : wire_process_admin_path(wire))
      end
    end
  end

  describe "reject" do
    let(:event) { create(:event, :with_positive_balance) }
    let(:manager) { create(:user) }

    before do
      create(:organizer_position, user: manager, event:, role: :manager)
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
    end

    it "lets a manager reject a pending wire" do
      wire = create(:wire, :pending, event:)
      create_session(manager, verified: true)

      post(:reject, params: { id: wire.id })

      expect(flash[:success]).to eq("Wire has been canceled.")
      expect(wire.reload).to be_rejected
      expect(wire.canonical_pending_transaction).to be_declined
    end

    it "doesn't let a manager reject a wire that was already sent" do
      wire = create(:wire, :approved, event:)
      create_session(manager, verified: true)

      expect { post(:reject, params: { id: wire.id }) }
        .not_to(change { Event.find(event.id).balance_available_v2_cents })

      expect(response).to have_http_status(:redirect)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(wire.reload).to be_approved
      expect(wire.canonical_pending_transaction).not_to be_declined
    end

    it "lets an admin reject a wire that was already sent" do
      wire = create(:wire, :approved, event:)
      create_session(create(:user, :make_admin), verified: true)

      post(:reject, params: { id: wire.id })

      expect(wire.reload).to be_rejected
      expect(wire.canonical_pending_transaction).to be_declined
    end

    it "tells an admin when a wire can no longer be rejected" do
      wire = create(:wire, :deposited, event:)
      create_session(create(:user, :make_admin), verified: true)

      post(:reject, params: { id: wire.id, comment: "Nope" })

      expect(response).to redirect_to(wire_process_admin_path(wire))
      expect(flash[:error]).to eq("This wire can't be rejected because it's already deposited.")
      expect(wire.reload).to be_deposited
      expect(wire.ledger_item.comments).to be_empty
    end
  end

  describe "track" do
    render_views

    let_it_be(:uetr) { "eb6305c9-1f7f-49de-aed0-16487c27b42d" }
    # Built once with its bank's country stubbed, as at creation, and found again per example.
    let_it_be(:wire) do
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
    let_it_be(:wire) do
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

  describe "update" do
    def create_wire
      user = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)

      stub_request(:get, "https://api.column.com/institutions/NOSCCATT")
        .to_return_json(
          status: 200,
          body: { country_code: "CA" }
        )

      event.wires.create!(user:, **wire_params)
    end

    it "allows admins to edit the currency and amount" do
      wire = create_wire
      expect(wire.canonical_pending_transaction.amount_cents).to eq(-500_00)

      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      patch(
        :update,
        params: {
          id: wire.id,
          wire: {
            currency: "CAD",
            amount: "600",
          }
        }
      )

      expect(response).to redirect_to(wire_process_admin_path(wire))

      wire.reload
      expect(wire.currency).to eq("CAD")
      expect(wire.amount_cents).to eq(600_00)
      expect(wire.canonical_pending_transaction.reload.amount_cents).to eq(-MoneyService.convert_to_usd(600_00, "CAD"))
    end

    it "is not allowed for non-admins" do
      wire = create_wire

      create_session(wire.user, verified: true)

      patch(
        :update,
        params: {
          id: wire.id,
          wire: { amount: "600" }
        }
      )

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(wire.reload.amount_cents).to eq(500_00)
    end
  end
end
