# frozen_string_literal: true

FactoryBot.define do
  factory :donation_field, class: "Donation::Field" do
    association :event
    sequence(:label) { |n| "School #{n}" }
    options { ["Lincoln High", "Roosevelt High"] }
  end
end
