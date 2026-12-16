# frozen_string_literal: true

require "rails_helper"

RSpec.describe CheckDepositPolicy, type: :policy do
  authz_equivalence(
    org: {
      "live"                   => -> { authz_org },
      "demo"                   => -> { authz_org(:demo_mode) },
      "without check deposits" => -> { authz_org(plan_type: Event::Plan::SpendOnly) },
    },
  ) do |event, user|
    records = { "someone else's" => CheckDeposit.new(event:, created_by: create(:user)) }
    records["the persona's"] = CheckDeposit.new(event:, created_by: user) if user
    records
  end
end
