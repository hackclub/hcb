# frozen_string_literal: true

require "rails_helper"

RSpec.describe UserPolicy, type: :policy do
  authz_equivalence do |_event, user|
    records = { "someone else" => create(:user) }
    records["the persona"] = user if user
    records
  end
end
