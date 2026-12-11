# frozen_string_literal: true

FactoryBot.define do
  factory :canonical_transaction do
    amount_cents { Faker::Number.number(digits: 4) }
    date { Faker::Date.backward(days: 14) }
    memo { Faker::Quote.matz }
    hashed_transactions { [association(:hashed_transaction, :plaid)] }

    transient do
      category_slug {}
    end

    after(:create) do |ct, context|
      if context.category_slug.present?
        # Creating a Stripe transaction can already categorize it (it's settled
        # and mapped straight away). The category the spec asked for wins.
        TransactionCategoryMapping.where(categorizable: ct).destroy_all
        ct.association(:category_mapping).reset
        ct.association(:category).reset

        TransactionCategoryService.new(model: ct).set!(slug: context.category_slug)
      end

      # When a spec passes `event:` (via the has_one :through association), map
      # the ledger item onto that event's ledger. See FactoryLedgerMapping.
      FactoryLedgerMapping.map_to_primary_ledger(ct)
    end
  end
end
