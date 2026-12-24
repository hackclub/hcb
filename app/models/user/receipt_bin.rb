# frozen_string_literal: true

class User
  class ReceiptBin
    def initialize(user)
      @user = user
    end

    def suggested_receipt_pairings(receipt: nil)
      receipts = Receipt.in_receipt_bin.where(user: @user)
      receipts = receipts.where(id: receipt.id) if receipt
      receipt_ids = receipts.ids
      # Don't suggest receipts ignored more than twice
      ineligible_receipt_ids = SuggestedPairing.ignored.where(receipt_id: receipt_ids).group("receipt_id").having("COUNT(*) >= 2").pluck(:receipt_id)

      SuggestedPairing
        .unreviewed
        .where(receipt_id: receipt_ids - ineligible_receipt_ids)
        .where("distance <= ?", ReceiptService::Match::MAX_DISTANCE)
        # Only get the closest pairing for each receipt
        .closest_eligible_first
        .select("DISTINCT ON (suggested_pairings.receipt_id) suggested_pairings.*")
        # What the pairing card reads per item: the ledger row (see Ledger::Query#execute) plus the card's stripe_card through linked_object
        .preload(receipt: { file_attachment: { blob: [:variant_records, { preview_image_attachment: { blob: :variant_records } }] } },
                 ledger_item: [{ linked_object: { stripe_card: :event } }, :tags, :hcb_code, { primary_ledger: [:event, { card_grant: :event }] }])
        .to_a
    end

  end

end
