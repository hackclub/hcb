# frozen_string_literal: true

require "rails_helper"

RSpec.describe Donation::TierPolicy, type: :policy do
  authz_equivalence do |event|
    {
      "a tier on the org"     => Donation::Tier.new(event:),
      "a tier without an org" => Donation::Tier.new,
    }
  end
end
