# frozen_string_literal: true

# A donation or invoice payment that its payer can dispute with their bank.
# `stripe_dispute_status` mirrors the status of the payment's Stripe dispute
# (https://docs.stripe.com/api/disputes/object#dispute_object-status), as
# ChargeDisputeService records it, so the organization can see why the money
# has left its account while ops respond to the dispute.
module ChargeDisputable
  extend ActiveSupport::Concern

  # Inquiries (`warning_*`) take no money, so they don't count
  OPEN_DISPUTE_STATUSES = %w[needs_response under_review].freeze

  def dispute_open?
    stripe_dispute_status.in?(OPEN_DISPUTE_STATUSES)
  end

  def dispute_lost?
    stripe_dispute_status == "lost"
  end

end
