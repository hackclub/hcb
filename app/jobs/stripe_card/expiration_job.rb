# frozen_string_literal: true

class StripeCard
  class ExpirationJob < ApplicationJob
    queue_as :low
    def perform
      today = Date.current
      cards = StripeCard.where.not(stripe_status: %w[canceled deleted]).where.not(stripe_id: nil).where.missing(:card_grant)

      cards.where("(stripe_exp_year, stripe_exp_month) < (?, ?)", today.year, today.month).find_each do |card|
        # Deliberately left frozen. Canceling a card ends its freeze
        # (StripeCard#effective_frozen_by ignores canceled cards), which would
        # let the cardholder order an unfrozen replacement through
        # Authz::StripeCardPolicy#replace_expired?. The card can't be used once it's
        # expired anyway, so the freeze is kept. This also means a frozen card
        # never gets the expired email.
        next if card.frozen?

        card.cancel!(cancellation_reason: :expired)
        # cards that expired last month (we dont notify for older ones)
        notify(card, :expired) if card.expires_on == today.prev_month.end_of_month
      rescue => e
        report(e, card)
      end

      # ~3 months before expiry
      reminder_month = today + 2.months
      # Marked as sent so running this again doesn't send another
      cards.where(stripe_exp_year: reminder_month.year, stripe_exp_month: reminder_month.month, expiration_reminder_sent_at: nil).find_each do |card|
        card.update!(expiration_reminder_sent_at: Time.current) if notify(card, :expiring_soon)
      rescue => e
        report(e, card)
      end
    end

    private

    def report(error, card)
      Rails.error.report(error, context: { stripe_card_id: card.id })
    end

    def notify(card, email)
      return false unless Authz.for(card.user).allowed_to?(:replace_expired?, card)

      StripeCardMailer.with(card_id: card.id).public_send(email).deliver_later
      true
    end

  end

end
