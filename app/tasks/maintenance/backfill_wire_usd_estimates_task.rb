# frozen_string_literal: true

module Maintenance
  # Stores a USD amount on wires in another currency that have no transaction to
  # read one from. Until now each page view converted them at that day's rate.
  # The rate on the day a wire was created wasn't kept, so this uses today's.
  #
  # Afterwards `collection` should be empty:
  #
  #   SELECT COUNT(*) FROM wires
  #   WHERE currency <> 'USD' AND usd_amount_cents_estimate IS NULL
  #     AND NOT EXISTS (SELECT 1 FROM canonical_transactions t WHERE t.hcb_code = 'HCB-310-' || wires.id)
  #     AND NOT EXISTS (SELECT 1 FROM canonical_pending_transactions t WHERE t.hcb_code = 'HCB-310-' || wires.id)
  class BackfillWireUsdEstimatesTask < MaintenanceTasks::Task
    def collection
      hcb_code_prefix = "HCB-#{TransactionGroupingEngine::Calculate::HcbCode::WIRE_CODE}-"

      Wire
        .where.not(currency: "USD")
        .where(usd_amount_cents_estimate: nil)
        .where("NOT EXISTS (SELECT 1 FROM canonical_transactions t WHERE t.hcb_code = ? || wires.id)", hcb_code_prefix)
        .where("NOT EXISTS (SELECT 1 FROM canonical_pending_transactions t WHERE t.hcb_code = ? || wires.id)", hcb_code_prefix)
    end

    def process(wire)
      wire.update_columns(usd_amount_cents_estimate: MoneyService.convert_to_usd(wire.amount_cents, wire.currency))
    end

  end
end
