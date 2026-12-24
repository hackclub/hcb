# frozen_string_literal: true

class Receipt
  class ShadowMatchJob < ApplicationJob
    queue_as :low

    MAX_RUNS_PER_HOUR = 50

    def perform(receipt_id, candidates, ruby_result)
      receipt = Receipt.find_by(id: receipt_id)
      return unless receipt&.file&.attached? && Flipper.enabled?(:receipt_matching_shadow, receipt.user)

      key = "receipt-matching-shadow:#{receipt.user_id}"
      count = Rails.cache.increment(key, 1, expires_in: 1.hour)
      return unless count && count <= MAX_RUNS_PER_HOUR

      ::ReceiptService::Match.new(receipt:, candidates:, ruby_result:).shadow!
    end

  end

end
