# frozen_string_literal: true

FactoryBot.define do
  factory :wise_transfer do
    association :event
    association :user
    amount_cents { 100_00 }
    currency { "GBP" }
    # Skips the live exchange rate that creating a transfer would fetch
    quoted_usd_amount_cents { 130_00 }
    usd_amount_cents { 130_00 }
    wise_id { "1234567890" }
    wise_recipient_id { "3e219880-5f3e-4230-8a5a-9c8c25af26bb" }
    payment_for { "Speaker fee" }
    recipient_country { "GB" }
    recipient_name { "Fiona Hackworth" }
    recipient_email { "fiona@example.com" }
    recipient_birthday { "01/15/1990" }
  end
end
