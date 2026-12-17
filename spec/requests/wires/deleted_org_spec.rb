# frozen_string_literal: true

require "rails_helper"

# Event is paranoid, so a wire outlives its org and `wire.event` is nil.
RSpec.describe "Wires of a deleted org", type: :request do
  before do
    stub_request(:get, /api\.column\.com\/institutions\/.*/)
      .to_return(status: 200, body: '{"country_code": "DE"}', headers: { "Content-Type" => "application/json" })
  end

  it "refuses to reject one" do
    event = create(:event, :with_positive_balance)
    former_manager = authz_position_user(event, :manager)
    wire = create(:wire, event:)
    event.destroy!
    authz_sign_in(former_manager)

    post reject_wire_path(wire)

    expect(authz_outcome(:web)).to eq(:denied)
    expect(wire.reload).to be_pending
  end
end
