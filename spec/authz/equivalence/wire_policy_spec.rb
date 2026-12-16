# frozen_string_literal: true

require "rails_helper"

RSpec.describe WirePolicy, type: :policy do
  authz_equivalence(org: { "live" => -> { authz_org }, "demo" => -> { authz_org(:demo_mode) } }) do |event, user|
    paying_out = ->(reporter) { Wire.new(event:).tap { it.association(:reimbursement_payout_holding).target = Reimbursement::PayoutHolding.new(report: Reimbursement::Report.new(user: reporter)) } }

    records = {
      "pending"                          => Wire.new(event:),
      "approved"                         => Wire.new(event:, aasm_state: "approved"),
      "paying out someone else's report" => paying_out.call(create(:user)),
    }
    records["paying out the persona's report"] = paying_out.call(user) if user
    records
  end
end
