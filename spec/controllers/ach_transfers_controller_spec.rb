# frozen_string_literal: true

require "rails_helper"

describe AchTransfersController do
  include SessionSupport

  describe "show" do
    it "redirects to hcb code only if user is an auditor or admin" do
      user = create(:user, :make_auditor)
      event = create(:event)
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      ach_transfer = create(:ach_transfer, event:)

      create_session(user, verified: true)

      get :show, params: { id: ach_transfer.id }
      expect(response).to redirect_to(hcb_code_path(ach_transfer.local_hcb_code.hashid))
    end
  end

  describe "cancel" do
    it "logs the cancellation under whoever canceled it, without making them its processor" do
      event = create(:event)
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      ach_transfer = create(:ach_transfer, event:)
      create_session(manager, verified: true)

      PublicActivity.with_tracking { post(:cancel, params: { id: ach_transfer.id }) }

      expect(ach_transfer.reload).to be_rejected
      expect(ach_transfer.processor).to be_nil
      activity = PublicActivity::Activity.where(trackable: ach_transfer).sole
      expect(activity.key).to eq("ach_transfer.canceled")
      expect(activity.owner).to eq(manager)
    end
  end

  describe "reverse" do
    # Funded, then sent, once for the group; each example reverses a refound
    # copy, which rolls back.
    let_it_be(:event) { create(:event) }
    let_it_be(:ach_transfer) do
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      create(:ach_transfer, event:, column_id: "acht_original", aasm_state: :deposited)
    end

    before do
      allow(ColumnService).to receive(:post).with("/transfers/ach/acht_original/reverse", anything).and_return({ "id" => "acht_reversal" })
    end

    it "sends the reversal to Column and remembers its id" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      post :reverse, params: { id: ach_transfer.id, reason: "incorrect_amount", description: "Paid twice" }

      expect(ColumnService).to have_received(:post).with(
        "/transfers/ach/acht_original/reverse",
        { reason: "incorrect_amount", description: "Paid twice", idempotency_key: "reverse_#{ach_transfer.id}" }
      )
      expect(ach_transfer.reload.reversal_column_id).to eq("acht_reversal")
      expect(ach_transfer).to be_deposited
      expect(response).to redirect_to(hcb_code_path(ach_transfer.local_hcb_code.hashid))
      expect(flash[:success]).to include("Reversal sent")
    end

    it "goes back to the page the button was on" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      post :reverse, params: { id: ach_transfer.id, reason: "incorrect_amount", redirect_to: ledger_item_path(ach_transfer.ledger_item) }

      expect(response).to redirect_to(ledger_item_path(ach_transfer.ledger_item))
      expect(ach_transfer.reload.reversal_column_id).to eq("acht_reversal")
    end

    it "ignores a redirect to another host" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      post :reverse, params: { id: ach_transfer.id, reason: "incorrect_amount", redirect_to: "https://example.com/phish" }

      expect(response).to redirect_to(hcb_code_path(ach_transfer.local_hcb_code.hashid))
    end

    it "requires sudo mode" do
      admin = create(:user, :make_admin)
      Flipper.enable(:sudo_mode_2015_07_21, admin)
      create_session(admin, verified: true)
      travel(3.hours)

      post :reverse, params: { id: ach_transfer.id, reason: "incorrect_amount" }

      expect(response).to have_http_status(:unauthorized)
      expect(ColumnService).not_to have_received(:post)
      expect(ach_transfer.reload.reversal_column_id).to be_nil
    end

    it "refuses a manager of the organization" do
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      create_session(manager, verified: true)

      post :reverse, params: { id: ach_transfer.id, reason: "incorrect_amount" }

      expect(ColumnService).not_to have_received(:post)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "shows Column's error when the reversal is refused" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)
      stub_request(:post, "https://api.column.com/transfers/ach/acht_original/reverse")
        .to_return_json(status: 400, body: { message: "Reversal window has passed" })
      allow(ColumnService).to receive(:post).and_call_original

      post :reverse, params: { id: ach_transfer.id, reason: "incorrect_amount" }

      expect(ach_transfer.reload.reversal_column_id).to be_nil
      expect(flash[:error]).to eq("Column rejected the reversal: Reversal window has passed")
    end

    it "refuses an unknown reason" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      post :reverse, params: { id: ach_transfer.id, reason: "felt_like_it" }

      expect(ColumnService).not_to have_received(:post)
      expect(flash[:error]).to include("unknown reversal reason")
    end
  end

  describe "validate_routing_number" do
    before do
      user = create(:user)
      create_session(user, verified: true)
    end

    it "doesn't perform a lookup when routing number is invalid" do
      expect(ColumnService).not_to receive(:get)

      get :validate_routing_number, params: { value: "not a routing number" }
    end

    it "handles unknown routing numbers" do
      stub_request(:get, "https://api.column.com/institutions/123456789")
        .to_return(status: 400)

      get :validate_routing_number, params: { value: "123456789" }

      expect(response.parsed_body).to eq({ "valid" => false, "hint" => "Bank not found for this routing number." })
    end

    it "returns bank name" do
      stub_request(:get, "https://api.column.com/institutions/083000137")
        .to_return_json(
          status: 200,
          body: {
            routing_number_type: "aba",
            ach_eligible: true,
            full_name: "JPMORGAN CHASE BANK, NA",
          }
        )

      get :validate_routing_number, params: { value: "083000137" }

      expect(response.parsed_body).to eq({ "valid" => true, "hint" => "Jpmorgan Chase Bank, Na" })
    end
  end

  describe "create" do
    render_views

    def ach_transfer_params
      {
        routing_number: "026002532",
        account_number: "123456789",
        recipient_email: "orpheus@example.com",
        bank_name: "The Bank of Nova Scotia",
        recipient_name: "Orpheus",
        amount_money: "100",
        payment_for: "Snacks",
        send_email_notification: false,
        invoiced_at: "2025-01-01"
      }
    end

    it "creates an ACH transfer" do
      user = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)

      create_session(user, verified: true)

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          ach_transfer: ach_transfer_params,
        }
      )

      expect(response).to redirect_to(event_transfers_path(event))

      ach_transfer = event.ach_transfers.sole
      expect(ach_transfer).to be_pending
      expect(ach_transfer.creator).to eq(user)
      expect(ach_transfer.routing_number).to eq("026002532")
      expect(ach_transfer.account_number).to eq("123456789")
      expect(ach_transfer.bank_name).to eq("The Bank of Nova Scotia")
      expect(ach_transfer.recipient_name).to eq("Orpheus")
      expect(ach_transfer.recipient_email).to eq("orpheus@example.com")
      expect(ach_transfer.amount).to eq(100_00)
      expect(ach_transfer.payment_for).to eq("Snacks")
      expect(ach_transfer.send_email_notification).to eq(false)
      expect(ach_transfer.invoiced_at).to eq(Date.new(2025, 1, 1))
    end

    it "re-renders the form when payment_for is too long" do
      user = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)

      create_session(user, verified: true)

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          ach_transfer: {
            **ach_transfer_params,
            payment_for: "a" * 256,
          }
        }
      )

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("is too long (maximum is 255 characters)")
      expect(event.ach_transfers).to be_empty
    end

    it "requires sudo mode if the amount is greater than 500" do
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
          ach_transfer: {
            **ach_transfer_params,
            amount_money: "500.01",
          }
        }
      )

      expect(response).to have_http_status(:unauthorized)
      expect(event.ach_transfers).to be_empty
      expect(response.body).to include("Confirm Access")

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          ach_transfer: {
            **ach_transfer_params,
            amount_money: "500.01",
          },
          _sudo: {
            submit_method: "email",
            login_code: last_emailed_login_code,
            login_id: user.logins.last.hashid,
          }
        }
      )

      expect(response).to redirect_to(event_transfers_path(event))
      ach_transfer = event.ach_transfers.sole
      expect(ach_transfer.payment_for).to eq("Snacks")
      expect(ach_transfer.amount).to eq(500_01)
    end

    it "does not leak another org's recipient bank details via payment_recipient_id" do
      user = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:, role: :manager)
      create_session(user, verified: true)

      foreign = create(
        :payment_recipient,
        event: create(:event),
        payment_model: "AchTransfer",
        account_number: "99887766554433",
        routing_number: "021000021",
        bank_name: "Victim Bank"
      )

      [foreign.hashid, foreign.id].each do |id|
        post(
          :create,
          params: { event_id: event.friendly_id, ach_transfer: { payment_recipient_id: id, amount_money: "1.00", recipient_email: "a@b.com", payment_for: "x" } }
        )

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).not_to include("99887766554433")
        expect(response.body).not_to include("Victim Bank")
        expect(event.ach_transfers).to be_empty
      end
    end
  end

  describe "edit" do
    render_views

    it "renders the edit form for admins" do
      event = create(:event)
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      ach_transfer = create(:ach_transfer, event:)
      create_session(create(:user, :make_admin), verified: true)

      get :edit, params: { id: ach_transfer.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Update ACH transfer")
    end

    it "does not render the edit form for non-admins" do
      event = create(:event)
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      ach_transfer = create(:ach_transfer, event:)
      create_session(create(:user, :make_auditor), verified: true)

      get :edit, params: { id: ach_transfer.id }

      expect(response).to have_http_status(:redirect)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "does not render the edit form for a transfer that is no longer pending" do
      event = create(:event)
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      ach_transfer = create(:ach_transfer, event:)
      ach_transfer.mark_in_transit!
      create_session(create(:user, :make_admin), verified: true)

      get :edit, params: { id: ach_transfer.id }

      expect(response).to have_http_status(:redirect)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end
  end

  describe "update" do
    render_views

    let(:event) { create(:event) }
    let(:ach_transfer) do
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      create(:ach_transfer, event:)
    end
    let(:params) { { id: ach_transfer.id, ach_transfer: { recipient_name: "New Name", account_number: "5555555555", amount_money: "1.00" } } }

    it "lets admins edit a pending transfer's details but not its amount" do
      create_session(create(:user, :make_admin), verified: true)

      expect { patch :update, params: params }.not_to(change { ach_transfer.reload.amount })

      expect(response).to redirect_to(ach_start_approval_admin_path(ach_transfer))
      expect(ach_transfer.recipient_name).to eq("New Name")
      expect(ach_transfer.account_number).to eq("5555555555")
    end

    it "syncs the edited details to the saved payment recipient" do
      create_session(create(:user, :make_admin), verified: true)
      expect(ach_transfer.payment_recipient).to be_present

      patch :update, params: params

      recipient = ach_transfer.reload.payment_recipient
      expect(recipient.name).to eq("New Name")
      expect(recipient.account_number).to eq("5555555555")
    end

    it "refreshes the pending transaction's and the ledger item's memo when the recipient is renamed" do
      create_session(create(:user, :make_admin), verified: true)

      patch :update, params: params

      expect(ach_transfer.reload.canonical_pending_transaction.memo).to eq("ACH to New Name")
      expect(ach_transfer.ledger_item.memo).to eq("ACH to New Name")
    end

    it "shows the edit in the activity feed" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      PublicActivity.with_tracking { patch :update, params: params }

      activity = PublicActivity::Activity.find_by!(trackable: ach_transfer, key: "ach_transfer.update")
      expect(activity.owner).to eq(admin)
      expect(activity.event_id).to eq(event.id)
    end

    it "leaves the activity feed alone when nothing was edited" do
      create_session(create(:user, :make_admin), verified: true)

      PublicActivity.with_tracking do
        patch :update, params: { id: ach_transfer.id, ach_transfer: { recipient_name: ach_transfer.recipient_name } }
      end

      expect(response).to redirect_to(ach_start_approval_admin_path(ach_transfer))
      expect(PublicActivity::Activity.where(trackable: ach_transfer, key: "ach_transfer.update")).to be_empty
    end

    it "requires sudo mode" do
      admin = create(:user, :make_admin)
      Flipper.enable(:sudo_mode_2015_07_21, admin)
      ach_transfer
      create_session(admin, verified: true)
      travel(3.hours)

      patch :update, params: params

      expect(response).to have_http_status(:unauthorized)
      expect(ach_transfer.reload.recipient_name).not_to eq("New Name")
    end

    it "does not let the bank details be blanked" do
      create_session(create(:user, :make_admin), verified: true)
      recipient = ach_transfer.payment_recipient

      expect {
        patch :update, params: { id: ach_transfer.id, ach_transfer: { routing_number: "", account_number: "", bank_name: "", recipient_name: "" } }
      }.not_to(change { [ach_transfer.reload.routing_number, ach_transfer.account_number, ach_transfer.bank_name, ach_transfer.recipient_name] })

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Routing number can&#39;t be blank", "Account number can&#39;t be blank", "Bank name can&#39;t be blank", "Recipient name can&#39;t be blank")
      recipient.reload
      expect(recipient.routing_number).to eq(ach_transfer.routing_number)
      expect(recipient.account_number).to eq(ach_transfer.account_number)
      expect(recipient.bank_name).to eq(ach_transfer.bank_name)
    end

    it "re-renders the form, saving nothing, when the saved recipient can't take the edit" do
      create_session(create(:user, :make_admin), verified: true)
      # The transfer only requires an email on create. Its saved recipient always does.
      ach_transfer.update_column(:recipient_email, nil)

      patch :update, params: params

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("update the saved recipient")
      expect(ach_transfer.reload.recipient_name).not_to eq("New Name")
      expect(ach_transfer.canonical_pending_transaction.memo).not_to eq("ACH to New Name")
      expect(ach_transfer.payment_recipient.name).not_to eq("New Name")
    end

    it "does not let an edit land on a transfer that was sent while it was being made" do
      create_session(create(:user, :make_admin), verified: true)
      # Runs between the first authorization and taking the lock, as an approval could.
      allow(controller).to receive(:enforce_sudo_mode) do
        AchTransfer.find(ach_transfer.id).mark_in_transit!
        true
      end

      patch :update, params: params

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(ach_transfer.reload).to be_in_transit
      expect(ach_transfer.recipient_name).not_to eq("New Name")
      expect(ach_transfer.payment_recipient.name).not_to eq("New Name")
    end

    it "re-renders the form when the update is invalid" do
      create_session(create(:user, :make_admin), verified: true)

      patch :update, params: { id: ach_transfer.id, ach_transfer: { routing_number: "123" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Update ACH transfer")
      expect(response.body).to include("must be 9 digits")
      expect(ach_transfer.reload.routing_number).not_to eq("123")
    end

    it "does not let non-admins edit" do
      create_session(create(:user, :make_auditor), verified: true)

      patch :update, params: params

      expect(response).to have_http_status(:redirect)
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(ach_transfer.reload.recipient_name).not_to eq("New Name")
    end

    it "does not let admins edit a transfer that has already been sent" do
      ach_transfer.mark_in_transit!
      create_session(create(:user, :make_admin), verified: true)

      patch :update, params: params

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(ach_transfer.reload.recipient_name).not_to eq("New Name")
    end

    it "does not let admins edit a scheduled transfer" do
      ach_transfer.mark_scheduled!
      create_session(create(:user, :make_admin), verified: true)

      patch :update, params: params

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(ach_transfer.reload.recipient_name).not_to eq("New Name")
    end
  end
end
