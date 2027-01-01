# frozen_string_literal: true

FactoryBot.define do
  factory :api_authorization do
    association(:user)
    association(:application, factory: [:oauth_application, :v5])
    kind { :oauth }
    scopes { "tags:read" }

    trait :personal_access_token do
      kind { :personal_access_token }
      application { nil }
      name { "Nightly script" }
      expires_at { 30.days.from_now }
    end
  end

  factory :oauth_application, class: "Doorkeeper::Application" do
    association(:owner, factory: :user)
    name { "Budget Buddy" }
    redirect_uri { "https://app.example.com/callback" }
    scopes { "read write" }

    trait :v5 do
      api_version { 5 }
      trusted { true }
      scopes { (Api::V5::Openapi::Loader.scopes - ["mcp"]).join(" ") }
    end
  end
end
