# frozen_string_literal: true

require "rails_helper"

RSpec.describe TagPolicy, type: :policy do
  # Callers ask create? about the org, and the rest about a tag or a transaction.
  on_tag = %i[show? update? destroy? toggle_tag?]

  authz_equivalence(asks: { "the org" => %i[create?], "a tag" => on_tag, "a transaction" => %i[update?], "a pending transaction" => %i[update?] }) do |event|
    {
      "the org"               => event,
      "a tag"                 => create(:tag, event:),
      "a transaction"         => create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) },
      "a pending transaction" => create(:canonical_pending_transaction, event:),
    }
  end
end
