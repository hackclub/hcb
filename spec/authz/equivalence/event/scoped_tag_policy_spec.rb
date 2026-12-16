# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event::ScopedTagPolicy, type: :policy do
  # Scoped tags belong to the parent org, so a child org's manager isn't one.
  authz_equivalence do |event|
    {
      "on the org"        => Event::ScopedTag.new(parent_event: event),
      "on the parent org" => Event::ScopedTag.new(parent_event: event.parent),
    }
  end
end
