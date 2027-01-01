# frozen_string_literal: true

# locals: (json:, payment:)

object_shape(json, payment) do
  json.status payment.aasm_state
  json.status_text payment.state_text
  json.amount_cents payment.amount_cents
  json.currency payment.currency
  json.purpose payment.purpose
  json.classification payment.classification
  json.cancelable payment.may_mark_canceled?
  json.retryable payment.retryable?

  # What the organization entered for a managed payee is its own data. What a
  # recipient entered is theirs.
  json.partial! "api/v4/payees/payout_method",
                payout_method: payment.payout_method,
                summary: payment.legal_entity&.managed? || recipient_payout_details?(payment.event)

  # The newest transfer made for this payment. `sent` payments whose transfer
  # bounced keep their status, so this is where a failure shows.
  if (attempt = payment.attempts.first)
    json.latest_attempt do
      json.status attempt.aasm_state
      json.status_text attempt.state_text
      json.transaction_id attempt.payout&.ledger_item&.hcb_code&.public_id
      json.failed_at attempt.failed_at
      json.created_at attempt.created_at
    end
  else
    json.latest_attempt nil
  end

  json.under_review_at payment.under_review_at
  json.sent_at payment.sent_at
  json.successful_at payment.successful_at
  json.rejected_at payment.rejected_at

  expand_association(json, :organization, payment.event, partial: "api/v4/events/event", as: :event)
  expand_association(json, :payee, payment.payee, partial: "api/v4/payees/payee", as: :payee)
  expand_association(json, :creator, payment.creator, partial: "api/v4/users/user", as: :user)
end
