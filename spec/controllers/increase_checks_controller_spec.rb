# frozen_string_literal: true

require "rails_helper"

RSpec.describe IncreaseChecksController do
  include SessionSupport
  render_views

  def build_check_attributes(overrides = {})
    {
      amount: 100_00,
      memo: "Test memo",
      payment_for: "Snacks",
      recipient_name: "Orpheus",
      recipient_email: "orpheus@example.com",
      address_line1: "15 Falls Rd.",
      address_line2: "",
      address_city: "Shelburne",
      address_state: "VT",
      address_zip: "05482",
    }.merge(overrides)
  end

  describe "approve" do
    it "credits the approval to the admin who approved it" do
      limit = create(:governance_admin_transfer_limit)
      event = create(:event, :with_positive_balance)
      check = event.increase_checks.create!(build_check_attributes(user: create(:user)))

      allow(ColumnService).to receive(:post).with(/\/account-numbers\z/, anything).and_return(
        { "id" => "acno_1234", "account_number" => "1234", "routing_number" => "1234", "bic" => "1234" }
      )
      allow(ColumnService).to receive(:post).with("/transfers/checks/issue", anything).and_return(
        { "id" => "chkt_1234", "status" => "issued", "delivery_status" => "created" }
      )

      create_session(limit.user, verified: true)

      PublicActivity.with_tracking { post(:approve, params: { id: check.id }) }

      expect(flash[:error]).to be_nil
      expect(check.reload).to be_approved
      expect(PublicActivity::Activity.find_by!(trackable: check, key: "increase_check.approved").owner).to eq(limit.user)
    end
  end

  describe "reject" do
    it "credits the rejection to the admin who rejected it" do
      admin = create(:user, :make_admin)
      event = create(:event, :with_positive_balance)
      check = event.increase_checks.create!(build_check_attributes(user: create(:user)))

      create_session(admin, verified: true)

      PublicActivity.with_tracking { post(:reject, params: { id: check.id }) }

      expect(check.reload).to be_rejected
      expect(PublicActivity::Activity.find_by!(trackable: check, key: "increase_check.rejected").owner).to eq(admin)
    end
  end

  describe "stop" do
    it "stops a stoppable check" do
      user = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)
      check = event.increase_checks.create!(
        build_check_attributes(column_id: "col_test123", column_status: "issued")
      )

      create_session(user, verified: true)

      allow(ColumnService).to receive(:post)
        .with("/transfers/checks/col_test123/stop-payment", idempotency_key: "stop_col_test123")
        .and_return({ "status" => "stopped", "delivery_status" => "failed" })

      post(:stop, params: { id: check.id })

      expect(response).to redirect_to(hcb_code_path(check.local_hcb_code))
      expect(check.reload.column_status).to eq("stopped")
    end

    it "denies users without transfer permissions" do
      user = create(:user)
      event = create(:event, :with_positive_balance)
      # no organizer position — user has no access to the event
      check = event.increase_checks.create!(
        build_check_attributes(column_id: "col_test456", column_status: "issued")
      )

      create_session(user, verified: true)

      post(:stop, params: { id: check.id })

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to be_present
    end

    it "denies stopping a check that is not in a stoppable state" do
      user = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)
      check = event.increase_checks.create!(
        build_check_attributes(column_id: "col_test789", column_status: "pending_deposit")
      )

      create_session(user, verified: true)

      post(:stop, params: { id: check.id })

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to be_present
    end
  end

  describe "create" do
    def increase_check_params
      {
        amount: "123.45",
        payment_for: "Snacks",
        memo: "Test memo",
        recipient_name: "Orpheus",
        recipient_email: "orpheus@example.com",
        address_line1: "15 Falls Rd.",
        address_line2: "",
        address_city: "Shelburne",
        address_state: "VT",
        address_zip: "05482",
        send_email_notification: "false",
      }
    end

    it "creates a new check" do
      user = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)

      create_session(user, verified: true)

      post(
        :create,
        params: {
          event_id: event.friendly_id,
          increase_check: increase_check_params,
        }
      )

      check = event.increase_checks.sole
      expect(response).to redirect_to(hcb_code_path(check.local_hcb_code))
      expect(check).to be_pending
      expect(check.amount).to eq(123_45)
      expect(check.payment_for).to eq("Snacks")
      expect(check.memo).to eq("Test memo")
      expect(check.recipient_name).to eq("Orpheus")
      expect(check.recipient_email).to eq("orpheus@example.com")
      expect(check.address_line1).to eq("15 Falls Rd.")
      expect(check.address_line2).to eq("")
      expect(check.address_city).to eq("Shelburne")
      expect(check.address_state).to eq("VT")
      expect(check.address_zip).to eq("05482")
      expect(check.send_email_notification).to eq(false)
    end

    it "saves the company with the recipient and fills it in when the recipient is picked again" do
      user = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)

      create_session(user, verified: true)

      post(:create, params: { event_id: event.friendly_id, increase_check: increase_check_params.merge(recipient_company: "  Hack Club  ") })
      first_check = event.increase_checks.sole
      expect(first_check.recipient_company).to eq("Hack Club")

      # A picked recipient's fieldset is disabled, so its details are not submitted.
      post(:create, params: {
             event_id: event.friendly_id,
             increase_check: increase_check_params.except(:recipient_company, :address_line1, :address_line2, :address_city, :address_state, :address_zip)
                                                  .merge(payment_recipient_id: first_check.payment_recipient.hashid)
           })

      second_check = event.increase_checks.where.not(id: first_check.id).sole
      expect(second_check.recipient_company).to eq("Hack Club")
      expect(second_check.address_line1).to eq("15 Falls Rd.")
    end

    it "requires sudo mode for transactions over $500" do
      user = create(:user)
      Flipper.enable(:sudo_mode_2015_07_21, user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event:)

      create_session(user, verified: true)

      travel(3.hours)

      params = {
        event_id: event.friendly_id,
        increase_check: {
          **increase_check_params,
          amount: "500.01",
        }
      }.freeze

      post(:create, params:)

      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to include("Confirm Access")
      expect(event.increase_checks).to be_empty

      post(
        :create,
        params: {
          **params,
          _sudo: {
            submit_method: "email",
            login_code: user.login_codes.last.code,
            login_id: user.logins.last.hashid,
          }
        }
      )

      check = event.increase_checks.sole
      expect(response).to redirect_to(hcb_code_path(check.local_hcb_code))
      expect(check.memo).to eq("Test memo")
      expect(check.amount).to eq(500_01)
    end
  end

  describe "edit" do
    it "renders the form for an admin on a pending check" do
      check = create(:increase_check)

      create_session(create(:user, :make_admin), verified: true)

      get :edit, params: { id: check }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(check.memo)
    end

    it "denies an organizer of the check's event" do
      user = create(:user)
      check = create(:increase_check)
      create(:organizer_position, user:, event: check.event)

      create_session(user, verified: true)

      get :edit, params: { id: check }

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to be_present
    end
  end

  describe "update" do
    def update_params(overrides = {})
      {
        memo: "Updated memo",
        amount: "200.00",
        payment_for: "New supplies",
        recipient_name: "Jane Smith",
        recipient_email: "jane@example.com",
        address_line1: "2 New Street",
        address_city: "Oakland",
        address_state: "CA",
        address_zip: "94601",
      }.merge(overrides)
    end

    it "updates the check and syncs its pending transaction amount" do
      check = create(:increase_check, amount: 100_00)

      create_session(create(:user, :make_admin), verified: true)

      patch :update, params: { id: check, increase_check: update_params }

      expect(response).to redirect_to(increase_check_process_admin_path(check))
      check.reload
      expect(check.memo).to eq("Updated memo")
      expect(check.amount).to eq(200_00)
      expect(check.recipient_name).to eq("Jane Smith")
      expect(check.address_line1).to eq("2 New Street")
      expect(check.canonical_pending_transaction.reload.amount_cents).to eq(-200_00)
    end

    it "rejects an amount increase beyond the event's available balance" do
      check = create(:increase_check, amount: 100_00)
      balance = check.event.balance_available_v2_cents

      create_session(create(:user, :make_admin), verified: true)

      patch :update, params: { id: check, increase_check: update_params(amount: ((check.amount + balance + 1) / 100.0).to_s) }

      expect(response).to have_http_status(:unprocessable_content)
      expect(check.reload.amount).to eq(100_00)
      expect(check.canonical_pending_transaction.reload.amount_cents).to eq(-100_00)
    end

    it "re-renders the form with the submitted values when invalid" do
      check = create(:increase_check)

      create_session(create(:user, :make_admin), verified: true)

      patch :update, params: { id: check, increase_check: update_params(memo: "x" * 41, recipient_name: "Unsaved Name") }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Unsaved Name")
      expect(check.reload.memo).not_to eq("x" * 41)
    end

    it "denies an organizer of the check's event" do
      user = create(:user)
      check = create(:increase_check)
      create(:organizer_position, user:, event: check.event)

      create_session(user, verified: true)

      expect {
        patch :update, params: { id: check, increase_check: update_params }
      }.not_to(change { check.reload.attributes })

      expect(response).to redirect_to(root_path)
    end

    it "denies updating a check that has already been approved" do
      check = create(:increase_check, :approved)

      create_session(create(:user, :make_admin), verified: true)

      expect {
        patch :update, params: { id: check, increase_check: update_params }
      }.not_to(change { check.reload.attributes })

      expect(response).to redirect_to(root_path)
    end

    it "denies updating a check that pays out a payment" do
      check = create(:increase_check)
      create(:payment_attempt, :check, :under_review, payout: check)

      create_session(create(:user, :make_admin), verified: true)

      expect {
        patch :update, params: { id: check, increase_check: update_params }
      }.not_to(change { check.reload.attributes })

      expect(response).to redirect_to(root_path)
    end
  end
end
