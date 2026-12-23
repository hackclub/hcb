# frozen_string_literal: true

FactoryBot.define do
  factory :organizer_position do
    association :user
    association :event
    organizer_position_invite do
      association(:organizer_position_invite, event:, user:)
    end

    # Skips validation, as a real owner needs a signed fiscal sponsorship contract
    trait :owner do
      role { :owner }
      to_create { |position| position.save!(validate: false) }
    end
  end
end
