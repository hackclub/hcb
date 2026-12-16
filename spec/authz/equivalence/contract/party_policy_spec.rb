# frozen_string_literal: true

require "rails_helper"

RSpec.describe Contract::PartyPolicy, type: :policy do
  authz_equivalence do |_event, user|
    other = create(:user)
    records = {
      "someone else's"        => Contract::Party.new(user: other, role: "signee"),
      "HCB's, someone else's" => Contract::Party.new(user: other, role: "hcb"),
      "an external party's"   => Contract::Party.new(external_email: "party@example.com", role: "signee"),
    }
    records["the persona's"] = Contract::Party.new(user:, role: "signee") if user
    records
  end
end
