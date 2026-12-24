# frozen_string_literal: true

# locals: (json:, card_grant:)

object_shape(json, card_grant) do
  expand_association(json, :user,         card_grant.user,  partial: "api/v4/users/user",   as: :user)
  expand_association(json, :organization, card_grant.event, partial: "api/v4/events/event", as: :event)
  json.call(
    card_grant,
    :amount_cents,
    :merchant_lock,
    :category_lock,
    :keyword_lock,
    :allowed_merchants,
    :allowed_categories,
    :purpose,
    :one_time_use,
    :pre_authorization_required
  )
  json.email card_grant.email if allowed_to?(:view_email?, card_grant)
  json.expires_on card_grant.expiration_at
  json.balance_cents card_grant.balance.cents if expand?(:balance_cents)
  json.status card_grant.status
  if expand?(:disbursements)
    json.disbursements card_grant.disbursements.order(created_at: :desc) do |disbursement|
      json.partial! "api/v4/transactions/disbursement", disbursement:
    end
  end
  json.card_id card_grant.stripe_card&.public_id
end
