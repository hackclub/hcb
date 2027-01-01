# frozen_string_literal: true

module Maintenance
  # Stores the payment method of donations paid before `payment_method_details`
  # existed. Makes one Stripe call per donation.
  #
  # Donations it can't fill in (ex. their payment intent no longer exists on
  # Stripe) are logged and left null, so once a run has finished these are
  # exactly the ones left:
  #   Maintenance::BackfillDonationPaymentMethodsTask.collection.pluck(:id)
  class BackfillDonationPaymentMethodsTask < MaintenanceTasks::Task
    # Keeps the task well under Stripe's rate limit, which live traffic shares.
    CALL_INTERVAL = 0.1.seconds
    MAX_RETRIES = 5

    def collection
      Donation.where(aasm_state: [:in_transit, :deposited, :refunded], payment_method_details: nil)
    end

    def process(donation)
      return skip(donation, "no payment intent") if donation.stripe_payment_intent_id.blank?

      details = Donation.payment_method_details_from(retrieve_payment_intent(donation))
      return skip(donation, "no charge on Stripe") if details.nil?

      # Skips callbacks, versions and `updated_at`: the donation didn't change.
      donation.update_columns(payment_method_details: details)
    rescue Stripe::InvalidRequestError => e
      raise unless e.code == "resource_missing"

      skip(donation, "payment intent not found on Stripe")
    end

    private

    # Not `Donation#payment_method`, which hides Stripe errors. A rate limit
    # would look like a donation without a payment method.
    def retrieve_payment_intent(donation)
      retries = 0

      begin
        sleep CALL_INTERVAL
        StripeService::PaymentIntent.retrieve(id: donation.stripe_payment_intent_id, expand: ["latest_charge"])
      rescue Stripe::RateLimitError
        # Raising stops the run, and resuming it starts at this donation.
        raise if retries >= MAX_RETRIES

        retries += 1
        sleep 2**retries
        retry
      end
    end

    def skip(donation, reason)
      Rails.logger.warn("[#{self.class.name}] skipped donation #{donation.id}: #{reason}")
    end

  end
end
