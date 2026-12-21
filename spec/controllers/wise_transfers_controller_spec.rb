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
