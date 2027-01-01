# frozen_string_literal: true

FactoryBot.define do
  factory :stripe_card do
    association :event
    association :stripe_cardholder

    trait :with_stripe_id do
      sequence(:stripe_id) { |n| "ic_#{n}" }
      stripe_brand { "Visa" }
      stripe_exp_month { "2" }
      stripe_exp_year { "2030" }
      last4 { "9876" }
      stripe_status { "active" }
    end

    trait :physical do
      card_type { "physical" }
      personalization_design { StripeCard::PersonalizationDesign.create!(event:, stripe_id: "pd_#{SecureRandom.hex(4)}", color: "black", stripe_status: "active") }
      stripe_shipping_name { "Riley" }
      stripe_shipping_address_line1 { "15 Falls Rd" }
      stripe_shipping_address_city { "Shelburne" }
      stripe_shipping_address_state { "VT" }
      stripe_shipping_address_postal_code { "05482" }
      stripe_shipping_address_country { "US" }
    end
  end
end
