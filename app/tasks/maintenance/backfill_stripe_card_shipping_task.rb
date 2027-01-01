# frozen_string_literal: true

module Maintenance
  # Fills in the shipping status, estimate, carrier and tracking number of
  # physical cards that haven't synced from Stripe since those columns were
  # added. Safe to re-run; it only looks at cards without a shipping status.
  #
  # This doesn't go through StripeCard#sync_from_stripe!, which cancels a card
  # and emails its cardholder when Stripe says it was returned. A backfill
  # shouldn't do either.
  #
  # To check the result, `collection.count` should be zero, or only count cards
  # that have no shipping details on Stripe or no longer exist there.
  class BackfillStripeCardShippingTask < MaintenanceTasks::Task
    # One Stripe request per card, so at most 5 a second. Stripe allows 25 a
    # second per endpoint, which the rest of HCB needs a share of.
    DELAY_BETWEEN_CARDS = 0.2
    MAX_RETRIES = 5

    def collection
      StripeCard.physical
                .where.not(stripe_id: nil)
                .where.not(stripe_status: "canceled")
                .where(stripe_shipping_status: nil)
    end

    def process(card)
      sleep DELAY_BETWEEN_CARDS

      # Not StripeCard#stripe_obj, which makes up a delivered card when the
      # request fails.
      shipping = retrieve_from_stripe(card)&.[](:shipping)
      return if shipping.nil?

      card.update_columns(StripeCard.shipping_details_from_stripe(shipping))
    end

    private

    # Once the retries run out, the error stops the run. Resuming it starts
    # again from the same card.
    def retrieve_from_stripe(card)
      retries = 0

      begin
        ::Stripe::Issuing::Card.retrieve(card.stripe_id)
      rescue ::Stripe::RateLimitError
        raise if retries >= MAX_RETRIES

        sleep (2**retries) + rand
        retries += 1
        retry
      rescue ::Stripe::InvalidRequestError => e
        raise unless e.code == "resource_missing"

        Rails.error.report(e, context: { stripe_card_id: card.id })
        nil
      end
    end

  end
end
