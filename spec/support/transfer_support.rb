# frozen_string_literal: true

module TransferSupport
  def create_transfer(model, event:)
    case model
    when "AchTransfer"
      create(:ach_transfer, event:)
    when "IncreaseCheck"
      IncreaseCheck.create!(
        event:,
        amount: 10_00,
        memo: "Venue deposit",
        payment_for: "Venue deposit",
        recipient_name: "Recipient",
        recipient_email: "recipient@example.com",
        address_line1: "1 Main St",
        address_city: "City",
        address_state: "CA",
        address_zip: "94000"
      )
    when "Wire"
      # A wire looks up its bank's country from the BIC on Column.
      stub_request(:get, /api\.column\.com\/institutions\//)
        .to_return(status: 200, body: '{"country_code": "DE"}', headers: { "Content-Type" => "application/json" })
      create(:wire, event:)
    when "WiseTransfer"
      WiseTransfer.create!(
        event:,
        user: create(:user),
        amount_cents: 100_00,
        currency: "GBP",
        recipient_country: "GB",
        recipient_name: "Recipient",
        recipient_email: "recipient@example.com",
        payment_for: "Speaker fee",
        # Set so the after_create hook skips generate_quote!, which would
        # otherwise reach for a live exchange rate.
        quoted_usd_amount_cents: 130_00,
        usd_amount_cents: 130_00
      )
    end
  end
end
