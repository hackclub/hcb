# frozen_string_literal: true

require "rails_helper"

RSpec.describe SponsorPolicy, type: :policy do
  authz_equivalence { |event| { "a sponsor on the org" => Sponsor.new(event:) } }
end
