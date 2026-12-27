# frozen_string_literal: true

require "rails_helper"

# Event is paranoid, so a check outlives its org and `check.event` is nil.
RSpec.describe "Checks of a deleted org", type: :request do
  let_it_be(:event) { create(:event, :with_positive_balance) }
  let(:former_manager) { authz_position_user(event, :manager) }
  let(:check) do
    event.increase_checks.create!(
      amount: 100_00, memo: "Test memo", payment_for: "Snacks", recipient_name: "Orpheus", recipient_email: "orpheus@example.com",
      address_line1: "15 Falls Rd.", address_city: "Shelburne", address_state: "VT", address_zip: "05482", user: former_manager
    )
  end

  it "refuses to reject one" do
    check
    event.destroy!
    authz_sign_in(former_manager)

    post reject_increase_check_path(check)

    expect(authz_outcome(:web)).to eq(:denied)
    expect(check.reload).to be_pending
  end

  it "refuses to stop one that could still be stopped" do
    check.update_columns(aasm_state: "approved", column_id: "chkt_1234", column_status: "issued")
    event.destroy!
    authz_sign_in(former_manager)

    post stop_increase_check_path(check)

    expect(authz_outcome(:web)).to eq(:denied)
  end
end
