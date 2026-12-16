# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::DonationPolicy, type: :policy do
  authz_equivalence(org: { "private" => -> { authz_org }, "transparent" => -> { authz_org(transparent: true) } }) do |event|
    {
      "pending"   => Donation.new(event:),
      "deposited" => Donation.new(event:, aasm_state: "deposited"),
    }
  end
end
