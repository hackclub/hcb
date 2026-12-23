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
end
