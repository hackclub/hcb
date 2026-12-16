# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaypalTransferPolicy, type: :policy do
  authz_equivalence(org: { "live" => -> { authz_org }, "demo" => -> { authz_org(:demo_mode) } }) do |event|
    { "on the org" => PaypalTransfer.new(event:) }
  end
end
