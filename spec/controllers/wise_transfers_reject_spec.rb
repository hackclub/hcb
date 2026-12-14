# frozen_string_literal: true

require "rails_helper"

RSpec.describe WiseTransfersController, type: :controller do
  include SessionSupport

  let(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  def create_wise_transfer(aasm_state:)
    WiseTransfer.create!(
      event: create(:event),
      user: create(:user),
      amount_cents: 100_00,
      currency: "GBP",
      recipient_country: "GB",
      recipient_name: "Fiona Hackworth",
      recipient_email: "fiona@example.com",
      payment_for: "Venue deposit",
      # Set so the after_create hook skips generate_quote!, which would
      # otherwise reach for a live exchange rate.
      quoted_usd_amount_cents: 130_00,
      aasm_state:
    )
  end

  describe "#reject" do
    it "rejects the transfer and logs the admin as the one who rejected it" do
      wise_transfer = create_wise_transfer(aasm_state: :pending)

      PublicActivity.with_tracking { post :reject, params: { id: wise_transfer.id, comment: "Missing documentation" } }

      expect(wise_transfer.reload).to be_rejected
      expect(flash[:success]).to eq("Wise transfer has been canceled.")

      activity = PublicActivity::Activity.find_by!(trackable: wise_transfer, key: "wise_transfer.rejected")
      expect(activity.owner).to eq(admin)
    end
  end

  describe "#mark_failed" do
    # Only a sent or deposited transfer can fail. A stale review screen may
    # still post here for one that hasn't gone out yet.
    it "refuses a transfer that hasn't been sent, pointing to reject instead" do
      wise_transfer = create_wise_transfer(aasm_state: :approved)

      post :mark_failed, params: { id: wise_transfer.id, reason: "Invalid account" }

      expect(wise_transfer.reload).to be_approved
      expect(wise_transfer.canonical_pending_transaction).not_to be_declined
      expect(flash[:error]).to eq("This Wise transfer is approved, so it can't be marked as failed. Reject it instead.")
    end
  end
end
