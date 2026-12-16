# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalPendingTransactionPolicy, type: :policy do
  authz_equivalence do |event|
    {
      "on the org" => create(:canonical_pending_transaction).tap { create(:canonical_pending_event_mapping, canonical_pending_transaction: it, event:) },
      "on no org"  => create(:canonical_pending_transaction),
    }
  end
end
