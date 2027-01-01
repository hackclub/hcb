# frozen_string_literal: true

require "rails_helper"

RSpec.describe AssignsCurrencyFirst do
  [Wire, WiseTransfer].each do |model|
    describe model do
      { "JPY" => 60_000, "TND" => 60_000_000, "EUR" => 60_000_00, "USD" => 60_000_00 }.each do |currency, amount_cents|
        it "stores 60,000 #{currency} as #{amount_cents} when the amount comes before the currency" do
          expect(model.new(amount: "60000", currency:).amount_cents).to eq(amount_cents)
        end
      end

      it "works with string keys and attributes=" do
        record = model.new
        record.attributes = { "amount" => "60000", "currency" => "JPY" }

        expect(record.amount_cents).to eq(60_000)
      end

      it "keeps the cents when only the currency changes" do
        record = model.new(amount_cents: 60_000, currency: "JPY")
        record.assign_attributes(currency: "USD")

        expect(record.amount_cents).to eq(60_000)
      end

      it "refuses params that haven't been permitted" do
        params = ActionController::Parameters.new(amount: "60000", currency: "JPY")

        expect { model.new(params) }.to raise_error(ActionController::UnfilteredParameters)
      end
    end
  end
end
