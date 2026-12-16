# frozen_string_literal: true

require "rails_helper"

RSpec.describe SponsorPolicy, type: :policy do
  authz_equivalence do |event|
    {
      "a sponsor on the org"                  => Sponsor.new(event:),
      # "sponsors can never be seen in transparency mode"
      "a sponsor on another org, transparent" => Sponsor.new(event: create(:event, is_public: true)),
      # SponsorsController#new without an event_id: staff only.
      "a sponsor on no org"                   => Sponsor.new,
    }
  end
end
