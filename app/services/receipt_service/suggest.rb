# frozen_string_literal: true

module ReceiptService
  # Reads a receipt (ReceiptService::Extract), then finds the user's card charges it could belong to
  # (ReceiptService::Match), and saves a SuggestedPairing for each. A receipt sent by email that matches
  # closely enough is attached automatically.
  class Suggest
    include Turbo::Streams::ActionHelper
    include Turbo::Streams::StreamName

    # An email receipt this close to a transaction is attached to it without asking.
    AUTO_ATTACH_DISTANCE = 20

    def initialize(receipt:)
      @receipt = receipt
    end

    def run!(include_details: false)
      return nil if user.nil?

      has_text = @receipt.has_textual_content?
      @extracted = ::ReceiptService::Extract.new(receipt: @receipt).run! if has_text

      # Matching is for receipts in the receipt bin; one that's already on a transaction has nothing to match.
      return nil unless Receipt.in_receipt_bin.exists?(@receipt.id)

      ledger_items = potential_ledger_items.to_a
      candidates = ledger_items.map { |ledger_item| ::ReceiptService::Match.candidate(ledger_item) }
      match = ::ReceiptService::Match.new(receipt: @receipt, extracted: @extracted,
                                          candidates: candidates.first(::ReceiptService::Match::MAX_CANDIDATES))

      # The Ruby matcher's answer is unused here (the pairings below are scored the same way, for every candidate);
      # the call is what lets the model read the receipt alongside it, when it should. Even a receipt the OCR
      # couldn't read goes through it, so the model can read the file itself.
      match.call
      return nil unless has_text

      pairings = ledger_items.zip(candidates).map do |ledger_item, candidate|
        { ledger_item:, distance: match.distance(candidate) }
      end

      if pairings.present?
        pairs = pairings.map do |pairing|
          {
            receipt_id: @receipt.id,
            ledger_item_id: pairing[:ledger_item].id,
            distance: pairing[:distance],
            aasm_state: "unreviewed"
          }
        end

        pairings = SuggestedPairing.upsert_all(pairs, unique_by: [:receipt_id, :ledger_item_id]) if pairs.any?

        if @receipt.receiptable.nil?
          content = turbo_stream_action_tag(:refresh_suggested_pairings)
          Turbo::StreamsChannel.broadcast_action_to([@receipt.user, :receipt_bin], action: :refresh_suggested_pairings)

          if @receipt.email_receipt_bin? && pair = @receipt.suggested_pairings
                                                           .unreviewed
                                                           .where("distance <= ?", AUTO_ATTACH_DISTANCE)
                                                           .order(:receipt_id, distance: :asc)
                                                           .select("DISTINCT ON (receipt_id) suggested_pairings.*")
                                                           .select { |pairing| pairing.ledger_item.missing_receipt? }
                                                           .first
            pair.mark_accepted!
            ReceiptMatch::Events.record!(receipt: @receipt, kind: "auto_attached", ledger_item: pair.ledger_item, human: false)

            return pair
          end
        end

        pairings
      end
    end

    private

    def user
      @receipt.user
    end

    # The user's card charges missing a receipt: the Receipt Bin's pile, in the order it shows them, so the
    # MAX_CANDIDATES cap keeps the newest and a tie goes to the most recent charge.
    def potential_ledger_items
      user.card_charges_missing_receipt.order(datetime: :desc)
    end

  end
end
