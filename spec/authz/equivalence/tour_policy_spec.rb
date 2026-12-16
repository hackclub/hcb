# frozen_string_literal: true

require "rails_helper"

RSpec.describe TourPolicy, type: :policy do
  authz_equivalence do |_event, user|
    records = { "someone else's tour" => Tour.new(tourable: OrganizerPosition.new(user: create(:user))) }
    records["the persona's own tour"] = Tour.new(tourable: OrganizerPosition.new(user:)) if user
    records
  end
end
