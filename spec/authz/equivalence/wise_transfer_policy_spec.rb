# frozen_string_literal: true

require "rails_helper"

RSpec.describe WiseTransferPolicy, type: :policy do
  authz_equivalence(
    org: { "live" => -> { authz_org }, "demo" => -> { authz_org(:demo_mode) } },
    uncovered: { generate_quote?: "every signed-in persona is on some org, and signed out Pundit raised" },
  ) do |event|
    { "on the org" => WiseTransfer.new(event:) }
  end
end
