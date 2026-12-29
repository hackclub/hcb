# frozen_string_literal: true

module BreakdownEngine
  class Merchants
    NETWORK_ID = "TRIM(UPPER(card_charges.merchant_network_id))"
    TOTAL = "SUM(ledger_items.amount_cents)"

    def initialize(event, start_date: nil, end_date: Time.now)
      @event = event
      @start_date = start_date
      @end_date = end_date
    end

    # The merchants with the most net card spending from the organization's own
    # ledger, leaving out what its card grants were spent on. Each row also
    # carries one of the merchant's charges, whose Stripe merchant name stands in
    # for merchants YellowPages doesn't know.
    def run
      rows = BreakdownEngine.card_charge_items(@event, start_date: @start_date, end_date: @end_date, include_card_grants: false)
                            .where.not(card_charges: { merchant_network_id: nil })
                            .group(Arel.sql(NETWORK_ID))
                            .having("#{TOTAL} < 0")
                            .order(Arel.sql("#{TOTAL} ASC"))
                            .limit(5)
                            .pluck(Arel.sql(NETWORK_ID), Arel.sql(TOTAL), Arel.sql("MAX(card_charges.id)"))

      names = rows.to_h { |network_id, _, _| [network_id, YellowPages::Merchant.lookup(network_id:).name] }

      unknown_charge_ids = rows.filter_map { |network_id, _, charge_id| charge_id if names[network_id].blank? }
      charges = CardCharge.includes(:raw_stripe_transactions, :raw_pending_stripe_transaction).where(id: unknown_charge_ids).index_by(&:id)

      rows.map do |network_id, amount_cents, charge_id|
        name = names[network_id].presence || charges[charge_id]&.merchant_data&.dig("name")&.strip.presence || network_id
        {
          truncated: name.truncate(15)&.titleize,
          name: name.titleize,
          value: -amount_cents.to_f / 100
        }
      end
    end

  end
end
