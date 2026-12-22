# frozen_string_literal: true

FactoryBot.define do
  factory :invoice do
    association :sponsor
    association :creator, factory: :user
    item_description { Faker::Commerce.product_name }
    item_amount { Faker::Number.number(digits: 4) }
    payout_creation_balance_net { Faker::Number.number(digits: 4) }
    payout_creation_balance_stripe_fee { Faker::Number.number(digits: 4) }
    # From `Date.current` (the app's time zone, UTC), not Faker's default of the
    # machine's `Date.today`, which in the evening in the Americas is already a
    # day behind, so "tomorrow" at midnight could fail the past-due-date validation.
    due_date { Faker::Date.forward(from: Date.current, days: 14) }
  end
end
