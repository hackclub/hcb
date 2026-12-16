# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::EventPolicy, type: :policy do
  authz_equivalence org: {
    "private"           => -> { authz_org },
    "transparent"       => -> { authz_org(transparent: true) },
    "transparent, demo" => -> { authz_org(:demo_mode, transparent: true) },
  } do |event|
    { "the org" => event }
  end
end
