# frozen_string_literal: true

FactoryBot.define do
  factory :canonical_event_mapping do
    association :canonical_transaction
    association :event

    # A Stripe transaction is mapped to its card's event as soon as it's
    # created (see CanonicalTransaction), so reuse that mapping rather than
    # colliding with it.
    initialize_with { CanonicalEventMapping.find_or_initialize_by(canonical_transaction:) }

    # Mirror production's Ledger::Mapper so `event.ledger` (and therefore
    # Event#balance) sees this transaction. See FactoryLedgerMapping.
    after(:create) do |mapping|
      FactoryLedgerMapping.map_to_primary_ledger(mapping.canonical_transaction)
    end
  end
end
