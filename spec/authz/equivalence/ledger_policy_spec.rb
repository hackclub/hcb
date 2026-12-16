# frozen_string_literal: true

require "rails_helper"

RSpec.describe LedgerPolicy, type: :policy do
  authz_equivalence org: -> { authz_org(:with_positive_balance) } do |event|
    {
      "org ledger"                   => event.ledger,
      "card grant ledger"            => create(:card_grant, event:).ledger,
      "legal entity ledger (no org)" => create(:legal_entity).ledger,
    }
  end
end
