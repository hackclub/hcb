# frozen_string_literal: true

require "rails_helper"

RSpec.describe WiseTransfersController do
  include SessionSupport

  let_it_be(:wise_transfer) do
    WiseTransfer.create!(
      event: create(:event, :with_positive_balance),
      user: create(:user),
      amount_cents: 100_00,
      currency: "GBP",
      recipient_country: "GB",
      recipient_name: "Fiona Hackworth",
      recipient_email: "fiona@example.com",
      payment_for: "Event venue",
      recipient_birthday: "01/15/1990",
      # Set so the after_create hook skips generate_quote!, which would
      # otherwise reach for a live exchange rate.
      quoted_usd_amount_cents: 130_00,
      usd_amount_cents: 130_00
    )
  end

  describe "#create" do
    render_views

    let(:user) { create(:user) }
    let(:event) { create(:event, :with_positive_balance) }

    before do
      Flipper.enable(:sudo_mode_2015_07_21, user)
      create(:organizer_position, user:, event:)
      create_session(user, verified: true)
      travel(3.hours)
    end

    def stub_quote(usd)
      stub_request(:post, "https://api.wise.com/v3/quotes").to_return_json(
        status: 200,
        body: { paymentOptions: [{ sourceAmount: usd, price: { items: [{ type: "PAYIN", value: { amount: 0 } }] } }] }
      )
    end

    def create_wise_transfer(amount:, currency: "GBP", **params)
      post(:create, params: {
             event_id: event.friendly_id,
             wise_transfer: {
               amount:,
               currency:,
               recipient_country: "GB",
               recipient_name: "Fiona Hackworth",
               recipient_email: "fiona@example.com",
               payment_for: "Event venue",
               recipient_birthday: "01/15/1990",
             },
             **params
           })
    end

    it "requires sudo mode when the amount is worth more than the threshold in USD" do
      stub_quote(670)

      create_wise_transfer(amount: "499.99")

      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to include("Confirm Access")
      expect(event.wise_transfers).to be_empty

      create_wise_transfer(
        amount: "499.99",
        _sudo: { submit_method: "email", login_code: last_emailed_login_code, login_id: user.logins.last.hashid }
      )

      expect(event.wise_transfers.sole.amount_cents).to eq(499_99)
    end

    it "doesn't require sudo mode when the amount is worth less than the threshold in USD, and gets one quote" do
      quote = stub_quote(400)

      create_wise_transfer(amount: "600", currency: "AUD")

      wise_transfer = event.wise_transfers.sole
      expect(response).to redirect_to(hcb_code_path(wise_transfer.local_hcb_code))
      expect(wise_transfer.quoted_usd_amount_cents).to eq(400_68) # includes the 0.17% ACH fee
      expect(quote).to have_been_requested.once
    end

    it "quotes a currency without cents at the amount entered" do
      quote = stub_quote(400).with(body: hash_including(targetCurrency: "JPY", targetAmount: "60000.0"))

      create_wise_transfer(amount: "60000", currency: "JPY")

      wise_transfer = event.wise_transfers.sole
      expect(wise_transfer.amount_cents).to eq(60_000)
      expect(wise_transfer.quoted_usd_amount_cents).to eq(400_68)
      expect(wise_transfer.canonical_pending_transaction.amount_cents).to eq(-400_68)
      expect(quote).to have_been_requested.once
    end

    it "requires sudo mode when Wise can't be reached" do
      stub_request(:post, "https://api.wise.com/v3/quotes").to_timeout

      create_wise_transfer(amount: "10")

      expect(response).to have_http_status(:unauthorized)
      expect(event.wise_transfers).to be_empty
    end

    it "requires sudo mode when Wise returns no payment options" do
      stub_request(:post, "https://api.wise.com/v3/quotes").to_return_json(status: 200, body: { paymentOptions: [] })

      create_wise_transfer(amount: "10")

      expect(response).to have_http_status(:unauthorized)
      expect(event.wise_transfers).to be_empty
    end
  end

  describe "#update" do
    def update_usd_amount(amount)
      patch(:update, params: { id: wise_transfer.id, wise_transfer: { usd_amount: amount } })
    end

    it "refuses an amount edit from an admin without a transfer limit" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      update_usd_amount("150.00")

      expect(response).to redirect_to(wise_transfer_process_admin_path(wise_transfer))
      expect(flash[:error]).to include("does not have an admin transfer limit configured")
      expect(wise_transfer.reload.usd_amount_cents).to eq(130_00)
      expect(wise_transfer.approval_attempts).to be_empty
    end

    it "denies an amount edit over the admin's limit and keeps the denial in the history" do
      limit = create(:governance_admin_transfer_limit, amount_cents: 140_00)
      create_session(limit.user, verified: true)

      update_usd_amount("150.00")

      expect(response).to redirect_to(wise_transfer_process_admin_path(wise_transfer))
      expect(flash[:error]).to be_present
      expect(wise_transfer.reload.usd_amount_cents).to eq(130_00)
      expect(wise_transfer.approval_attempts.sole).to be_denied
    end

    it "saves an amount edit within the admin's limit" do
      limit = create(:governance_admin_transfer_limit, amount_cents: 1_000_00)
      create_session(limit.user, verified: true)

      update_usd_amount("150.00")

      expect(flash[:success]).to eq("Edited the Wise transfer.")
      expect(wise_transfer.reload.usd_amount_cents).to eq(150_00)
      expect(wise_transfer.approval_attempts.sole).to be_approved
    end

    it "doesn't use the admin's limit when the save fails" do
      limit = create(:governance_admin_transfer_limit, amount_cents: 1_000_00)
      create_session(limit.user, verified: true)
      wise_transfer # create it before stubbing save!
      allow_any_instance_of(WiseTransfer).to receive(:save!).and_raise(ActiveRecord::RecordInvalid.new(WiseTransfer.new))

      update_usd_amount("150.00")

      expect(flash[:error]).to be_present
      expect(wise_transfer.reload.usd_amount_cents).to eq(130_00)
      expect(wise_transfer.approval_attempts).to be_empty
      expect(limit.reload.used_amount_cents).to eq(0)
    end
  end

  def create_wise_transfer(**attrs)
    WiseTransfer.create!(
      event: create(:event),
      user: create(:user),
      amount_cents: 100_00,
      currency: "CAD",
      recipient_country: "CA",
      recipient_name: "Fiona Hackworth",
      recipient_email: "fiona@example.com",
      address_line1: "1 Main Street",
      address_city: "Ottawa",
      address_state: "Ontario",
      address_postal_code: "K1A 0A6",
      payment_for: "Speaker fee",
      account_holder: "Fiona Hackworth",
      bank_name: "Royal Bank of Canada",
      account_type: "bank_account",
      institution_number: "003",
      branch_number: "12345",
      account_number: "1234567",
      # Set so the after_create hook skips generate_quote!, which would
      # otherwise reach for a live exchange rate.
      quoted_usd_amount_cents: 75_00,
      **attrs
    )
  end

  describe "edit" do
    render_views

    it "renders the form with the transfer's current details" do
      admin = create(:user, :make_admin)
      wise_transfer = create_wise_transfer

      create_session(admin, verified: true)

      get :edit, params: { id: wise_transfer.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Fiona Hackworth")
      expect(response.body).to include("1234567")
      expect(response.body).to include('<option selected="selected" value="bank_account">')
    end

    it "is not available once the transfer has been sent" do
      admin = create(:user, :make_admin)
      wise_transfer = create_wise_transfer(
        aasm_state: "sent",
        wise_id: "1234567",
        wise_recipient_id: "0199a1f0-7c3a-4a0b-9b2e-6d1f8a3c5e47",
        usd_amount_cents: 75_00
      )

      create_session(admin, verified: true)

      get :edit, params: { id: wise_transfer.id }

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end
  end

  describe "update" do
    it "updates the recipient and bank details" do
      admin = create(:user, :make_admin)
      wise_transfer = create_wise_transfer(aasm_state: "approved")

      create_session(admin, verified: true)

      patch(
        :update,
        params: {
          id: wise_transfer.id,
          wise_transfer: {
            recipient_name: "Orpheus",
            address_line1: "2 Main Street",
            account_number: "7654321",
          }
        }
      )

      expect(response).to redirect_to(wise_transfer_process_admin_path(wise_transfer))
      expect(flash[:success]).to eq("Edited the Wise transfer.")

      wise_transfer.reload
      expect(wise_transfer.recipient_name).to eq("Orpheus")
      expect(wise_transfer.address_line1).to eq("2 Main Street")
      expect(wise_transfer.account_number).to eq("7654321")
      # Fields that weren't submitted are left alone.
      expect(wise_transfer.institution_number).to eq("003")
      expect(wise_transfer.recipient_email).to eq("fiona@example.com")
    end

    it "does not allow changes once the transfer has been sent" do
      admin = create(:user, :make_admin)
      wise_transfer = create_wise_transfer(
        aasm_state: "sent",
        wise_id: "1234567",
        wise_recipient_id: "0199a1f0-7c3a-4a0b-9b2e-6d1f8a3c5e47",
        usd_amount_cents: 75_00
      )

      create_session(admin, verified: true)

      patch :update, params: { id: wise_transfer.id, wise_transfer: { recipient_name: "Orpheus" } }

      expect(flash[:error]).to eq("You are not authorized to perform this action.")
      expect(wise_transfer.reload.recipient_name).to eq("Fiona Hackworth")
    end
  end
end
