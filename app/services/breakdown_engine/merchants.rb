# frozen_string_literal: true

module BreakdownEngine
  class Merchants
    def initialize(event, start_date: nil, end_date: Time.now)
      @event = event
      @start_date = start_date
      @end_date = end_date
    end

    def run
      amounts = BreakdownEngine.card_charge_items(@event, start_date: @start_date, end_date: @end_date)
                               .where.not(card_charges: { merchant_network_id: nil })
                               .group("TRIM(UPPER(card_charges.merchant_network_id))")
                               .order(Arel.sql("SUM(ledger_items.amount_cents) ASC"))
                               .limit(15)
                               .sum("ledger_items.amount_cents")

      merchants = amounts.filter_map do |network_id, amount_cents|
        next if amount_cents >= 0

        name = YellowPages::Merchant.lookup(network_id:).name || fallback_name(network_id) || network_id
        {
          truncated: name.truncate(15)&.titleize,
          name: name.titleize,
          value: -amount_cents.to_f / 100
        }
      end

      merchants.sort_by! { |merchant| -merchant[:value] }
      merchants.first(5)
    end

    private

    # The name Stripe gave the merchant on one of the organization's charges,
    # for merchants YellowPages doesn't know.
    def fallback_name(network_id)
      BreakdownEngine.card_charge_items(@event, start_date: @start_date, end_date: @end_date)
                     .where("TRIM(UPPER(card_charges.merchant_network_id)) = ?", network_id)
                     .pick("card_charges.id")
                     &.then { |id| CardCharge.find(id).merchant_data&.dig("name")&.strip.presence }
    end

  end
end
