# frozen_string_literal: true

FactoryBot.define do
  factory :user do
    # Unique in the process: users shared across a file with let_it_be live
    # next to the ones each example makes. A sequence, not
    # `Faker::Internet.unique`, which gets slower as its set grows.
    sequence(:email) { |n| "factory-user-#{n}@example.com" }
    # friendly_id would build the slug from the name on create, with two
    # queries to find a free one. A unique slug up front skips them.
    sequence(:slug) { |n| "factory-user-#{n}" }
    # `Faker::Name.name` can add titles and suffixes ("Van Feest Jr.") that
    # Namae can't parse, which leaves the legal first name blank.
    full_name { "#{Faker::Name.first_name} #{Faker::Name.last_name}" }
    session_validity_preference { SessionsHelper::SESSION_DURATION_OPTIONS.fetch("3 days") }
    verified { true }

    trait :make_admin do
      access_level { :admin }
    end

    trait :make_auditor do
      access_level { :auditor }
    end

    # Two-factor authentication needs a verified second factor, and saving a
    # new phone number un-verifies it, so the switches go on after creation.
    trait :with_two_factor_authentication do
      phone_number { "+18556254225" }

      after(:create) do |user|
        user.update!(phone_number_verified: true, use_two_factor_authentication: true)
      end
    end
  end
end
