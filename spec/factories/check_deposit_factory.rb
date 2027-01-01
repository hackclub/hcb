# frozen_string_literal: true

FactoryBot.define do
  factory :check_deposit do
    association :event
    association :created_by, factory: :user
    amount_cents { 25_00 }
    front { { io: Rails.root.join("spec/fixtures/files/receipt.png").open, filename: "front.png", content_type: "image/png" } }
    back { { io: Rails.root.join("spec/fixtures/files/receipt.png").open, filename: "back.png", content_type: "image/png" } }
  end
end
