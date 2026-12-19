# frozen_string_literal: true

# == Schema Information
#
# Table name: stripe_topups
#
#  id                   :bigint           not null, primary key
#  amount_cents         :integer          not null
#  description          :string           not null
#  metadata             :jsonb
#  statement_descriptor :string           not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  stripe_id            :string
#
# Indexes
#
#  index_stripe_topups_on_stripe_id  (stripe_id) UNIQUE
#
class StripeTopup < ApplicationRecord
  after_create_commit :create_on_stripe!, unless: -> { stripe_id.present? }

  # Creates the top-up on Stripe, unless it already has been. A top-up whose
  # Stripe call failed keeps a blank `stripe_id`, so call this again to retry:
  # the row lock stops two callers from racing, and the idempotency key stops
  # Stripe from creating it twice if an earlier call got through but saving its
  # id didn't.
  def create_on_stripe!
    with_lock do
      next if stripe_id.present?

      topup = StripeService::Topup.create(
        {
          amount: amount_cents,
          currency: "usd",
          statement_descriptor:,
          description:,
          metadata:
        },
        { idempotency_key: "stripe-topup-#{id}" }
      )
      update!(stripe_id: topup.id)
    end
  end

end
