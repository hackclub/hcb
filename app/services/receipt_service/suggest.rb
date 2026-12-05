# frozen_string_literal: true

module ReceiptService
  class Suggest
    AUTO_ATTACH_DISTANCE = 20

    def initialize(receipt:)
      @receipt = receipt
    end

    def run!(resuggestion: false)
      user = @receipt.user
      return unless user
      return if resuggestion && @receipt.receiptable.present?

      extracted = @receipt.data_extracted? ? @receipt : Extract.new(receipt: @receipt).run!
      return unless Receipt.in_receipt_bin.exists?(@receipt.id)

      ledger_items = user.card_charges_missing_receipt.order(datetime: :desc, id: :desc).to_a
      candidates = ledger_items.map { |item| Match.candidate(item) }
      match = Match.new(receipt: @receipt, extracted:, candidates: [])
      pairings = ledger_items.zip(candidates).filter_map do |item, candidate|
        distance = match.distance(candidate)
        { receipt_id: @receipt.id, ledger_item_id: item.id, distance:, aasm_state: "unreviewed" } if distance
      end

      auto_attached = nil
      ruby_pick = nil
      saved_pairings = nil
      fresh_receipt = nil
      shadow = candidates.any? && Flipper.enabled?(:receipt_matching_shadow, user)

      Receipt.transaction do
        fresh_receipt = Receipt.in_receipt_bin.lock.find_by(id: @receipt.id)
        return unless fresh_receipt

        if pairings.any?
          saved_pairings = SuggestedPairing.upsert_all(pairings, unique_by: [:receipt_id, :ledger_item_id], update_only: [:distance])
          auto_attached = auto_attach(fresh_receipt) if !resuggestion && fresh_receipt.email_receipt_bin?
          ruby_pick = auto_attached || User::ReceiptBin.new(user).suggested_receipt_pairings(receipt: fresh_receipt).first if shadow
        end
      end

      if pairings.any?
        Turbo::StreamsChannel.broadcast_action_to([user, :receipt_bin], action: :refresh_suggested_pairings)
      end

      if shadow
        MatchLog.record!(receipt: fresh_receipt, kind: "auto_attached", ledger_item: auto_attached.ledger_item, human: false) if auto_attached
        ruby_result = Match.result_for(ruby_pick&.ledger_item&.public_id, ruby_pick&.distance)
        enqueue_shadow(candidates.first(Match::MAX_CANDIDATES), ruby_result)
      end

      auto_attached || saved_pairings
    end

    private

    def enqueue_shadow(candidates, ruby_result)
      Receipt::ShadowMatchJob.perform_later(@receipt.id, candidates, ruby_result)
    rescue ActiveJob::EnqueueError, RedisClient::Error, ConnectionPool::TimeoutError => e
      Rails.error.report(e, handled: true, context: { receipt_id: @receipt.id })
    end

    def auto_attach(receipt)
      pair = receipt.suggested_pairings.unreviewed.where("distance <= ?", AUTO_ATTACH_DISTANCE).closest_eligible_first.first
      return unless pair

      ledger_item = Ledger::Item.missing_receipt.lock("FOR NO KEY UPDATE").find_by(id: pair.ledger_item_id)
      return unless ledger_item

      pair.ledger_item = ledger_item
      pair.mark_accepted!
      pair
    end

  end
end
