# frozen_string_literal: true

FactoryBot.define do
  factory :paypal_transfer do
    association :event
    association :user
    amount_cents { 25_00 }
    memo { "Stickers" }
    payment_for { "Stickers" }
    recipient_name { "Orpheus" }
    recipient_email { "orpheus@example.com" }

    # New PayPal transfers are refused at validation, so save past it to stand
    # in for one created before that.
    to_create { |transfer| transfer.save!(validate: false) }
  end
end
