# frozen_string_literal: true

require "rails_helper"

RSpec.describe User::EmailUpdatePolicy, type: :policy do
  authz_equivalence do |_event, user|
    records = { "someone else's" => User::EmailUpdate.new(user: create(:user)) }
    records["the persona's"] = User::EmailUpdate.new(user:) if user
    records
  end
end
