# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalTransactionPolicy, type: :policy do
  authz_equivalence do |event|
    {
      # Reloaded: creating the transaction caches its `event` as nil, before
      # the mapping exists, and it would answer like "on no org".
      "on the org" => create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) }.reload,
      "on no org"  => create(:canonical_transaction),
    }
  end
end
