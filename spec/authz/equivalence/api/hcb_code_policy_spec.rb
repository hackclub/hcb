# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::HcbCodePolicy, type: :policy do
  authz_equivalence(org: { "private" => -> { authz_org }, "transparent" => -> { authz_org(transparent: true) } }) do |event|
    {
      "on the org" => create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) }.local_hcb_code,
      "on no org"  => create(:canonical_transaction).local_hcb_code,
    }
  end
end
