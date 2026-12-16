# frozen_string_literal: true

require "rails_helper"

RSpec.describe IncreaseCheckPolicy, type: :policy do
  authz_equivalence(org: { "live" => -> { authz_org }, "demo" => -> { authz_org(:demo_mode) } }) do |event|
    {
      "not yet issued" => IncreaseCheck.new(event:),
      "issued"         => IncreaseCheck.new(event:, column_status: "issued"),
    }
  end
end
