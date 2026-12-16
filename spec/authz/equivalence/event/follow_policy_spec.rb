# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event::FollowPolicy, type: :policy do
  authz_equivalence do |event, user|
    {
      "the persona's follow" => Event::Follow.new(user:, event:),
      "someone else's"       => Event::Follow.new(user: create(:user), event:),
    }
  end
end
