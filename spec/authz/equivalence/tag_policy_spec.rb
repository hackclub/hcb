# frozen_string_literal: true

require "rails_helper"

RSpec.describe TagPolicy, type: :policy do
  # Callers ask create? about the org, and the rest about a tag or a transaction.
  on_tag = %i[show? update? destroy? toggle_tag?]

  asks = {
    "the org" => %i[create?], "no org" => %i[create?],
    "a tag" => on_tag, "a tag on another org, transparent" => on_tag,
    "a transaction" => %i[update?], "a pending transaction" => %i[update?],
  }

  authz_equivalence(asks:) do |event|
    {
      "the org"                           => event,
      # Tag menus render where there's no org (hcb_codes/_tags): nobody may create, staff included.
      "no org"                            => nil,
      "a tag"                             => create(:tag, event:),
      "a tag on another org, transparent" => create(:tag, event: create(:event, is_public: true)),
      "a transaction"                     => create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) },
      "a pending transaction"             => create(:canonical_pending_transaction, event:),
    }
  end
end
