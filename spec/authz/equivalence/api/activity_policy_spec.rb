# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::ActivityPolicy, type: :policy do
  authz_equivalence(
    org: {
      "private"                  => -> { authz_org },
      "transparent"              => -> { authz_org(transparent: true) },
      "transparent, demo"        => -> { authz_org(:demo_mode, transparent: true) },
      "transparent, not indexed" => -> { authz_org(transparent: true, is_indexable: false) },
    },
  ) do |event|
    private_org = create(:event)
    {
      "about the org"            => PublicActivity::Activity.new(event_id: event.id),
      "to the org, from another" => PublicActivity::Activity.new(event_id: private_org.id, recipient: event),
      "from the org, to another" => PublicActivity::Activity.new(event_id: event.id, recipient: private_org),
      "about no org"             => PublicActivity::Activity.new,
    }
  end
end
