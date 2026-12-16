# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCardPolicy, type: :policy do
  authz_equivalence(org: { "live" => -> { authz_org }, "financially frozen" => -> { authz_org(financially_frozen: true) } }) do |event, user|
    other = create(:user)
    card = lambda do |cardholder, **attrs|
      StripeCard.new(event:, stripe_cardholder: StripeCardholder.new(user: cardholder), stripe_status: "active", **attrs).tap do
        it.association(:user).target = cardholder
      end
    end
    frozen = { stripe_status: "inactive", initially_activated: true }
    # Inside the window when it can be replaced for expiring
    expiring = { initially_activated: true, stripe_exp_year: 1.month.from_now.year, stripe_exp_month: 1.month.from_now.month }
    records = {
      "someone else's"                              => card.call(other),
      "someone else's, frozen by them"              => card.call(other, **frozen, last_frozen_by: other),
      "someone else's, canceled"                    => card.call(other, stripe_status: "canceled"),
      "a locked user's"                             => card.call(create(:user, locked_at: Time.current), **frozen),
      "someone else's grant card"                   => card.call(other, card_grant: CardGrant.new(event:, user: other)),
      "someone else's, expiring"                    => card.call(other, **expiring),
      # The org is soft-deleted, so the card's event reads as nil.
      "someone else's, org deleted"                 => card.call(other).tap { it.event = nil },
      "someone else's, frozen by them, org deleted" => card.call(other, **frozen, last_frozen_by: other).tap { it.event = nil },
    }
    if user
      records["the persona's"] = card.call(user)
      records["the persona's, canceled"] = card.call(user, stripe_status: "canceled")
      records["the persona's, frozen by themself"] = card.call(user, **frozen, last_frozen_by: user)
      records["the persona's, frozen by someone else"] = card.call(user, **frozen, last_frozen_by: other)
      records["the persona's, expiring"] = card.call(user, **expiring)
      records["the persona's grant card"] = card.call(user, card_grant: CardGrant.new(event:, user:))
      records["the persona's grant card, awaiting pre-authorization"] =
        card.call(user, card_grant: CardGrant.new(event:, user:, pre_authorization: CardGrant::PreAuthorization.new))
    end
    records
  end
end
