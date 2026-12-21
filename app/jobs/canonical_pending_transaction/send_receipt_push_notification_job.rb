# frozen_string_literal: true

class CanonicalPendingTransaction
  # Asks the cardholder for a receipt right after they use their card. Tapping it opens the receipt picker in HCB Mobile.
  class SendReceiptPushNotificationJob < ApplicationJob
    queue_as :critical

    def perform(cpt)
      user = cpt.stripe_card&.user
      return if user.nil? || user.charge_notifications_nothing?
      return unless cpt.ledger_item&.missing_receipt?

      transaction_id = cpt.local_hcb_code.public_id
      message = {
        title: "#{cpt.amount.abs.format} at #{cpt.memo}",
        body: "Tap to add your receipt.",
        sound: "default",
        data: { type: "missing_receipt", transaction_id: },
        # If a notification is sent twice, the second replaces the first
        collapseId: transaction_id,
        tag: transaction_id,
        ttl: 1.day.to_i
      }

      user.push_tokens.find_each { |push_token| User::PushToken::DeliverJob.perform_later(push_token, user:, message:) }
    end

  end

end
