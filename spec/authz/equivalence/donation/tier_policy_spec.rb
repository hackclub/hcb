# frozen_string_literal: true

require "rails_helper"

RSpec.describe Donation::TierPolicy, type: :policy do
  authz_equivalence { |event| { "a tier on the org" => Donation::Tier.new(event:) } }
end
