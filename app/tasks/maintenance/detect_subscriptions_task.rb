# frozen_string_literal: true

module Maintenance
  # Rebuilds subscriptions one ledger and merchant at a time, from that
  # merchant's charges on the ledger, oldest first (see
  # Ledger::Subscription::Detect.rebuild). Safe to re-run, e.g. after changing the
  # detection rules.
  #
  # Run BackfillCardChargeAuthorizationMethodsTask first, so in-person charges
  # are left out. A charge that settles while its ledger and merchant are being
  # rebuilt waits for the rebuild (see Ledger::Subscription::Detect.lock!).
  class DetectSubscriptionsTask < MaintenanceTasks::Task
    # Resume by ledger ID without materializing every ledger/merchant pair.
    def collection
      Ledger.where(primary: true)
    end

    def process(ledger)
      charges = CardCharge.where.not(stripe_card_id: nil).where.not(merchant_network_id: [nil, ""]).card_not_present
      merchants = Ledger::Item.subscription_eligible.with_primary_ledger(ledger.id)
                              .joins("JOIN card_charges ON card_charges.id = ledger_items.linked_object_id")
                              .merge(charges)
                              .group("card_charges.merchant_network_id")
                              .having("COUNT(*) >= ?", Ledger::Subscription::Detect::MIN_YEARLY_CHARGES)
                              .pluck("card_charges.merchant_network_id")

      # Also remove stale subscriptions whose charges are no longer eligible.
      (merchants | ledger.subscriptions.distinct.pluck(:merchant_key)).each do |merchant_key|
        Ledger::Subscription::Detect.rebuild(ledger:, merchant_key:)
      end
    end

  end
end
