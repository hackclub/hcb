# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::WiseTransferPolicy, type: :policy do
  authz_equivalence(org: { "private" => -> { authz_org }, "transparent" => -> { authz_org(transparent: true) } }) do |event|
    { "on the org" => WiseTransfer.new(event:) }
  end
end
