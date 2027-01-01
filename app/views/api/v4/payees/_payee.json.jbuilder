# frozen_string_literal: true

# locals: (json:, payee:)

object_shape(json, payee) do
  json.name payee.display_name
  json.email payee.email

  # Managed payees have their payout details entered by the organization, so it
  # sees which are saved. Anyone else's are their own.
  managed = payee.managed?
  json.managed managed
  json.entity_type managed ? payee.legal_entity.entity_type : nil
  json.partial! "api/v4/payees/payout_method", payout_method: managed ? payee.legal_entity.default_payout_method : nil

  json.archived_at payee.archived_at

  expand_association(json, :organization, payee.event, partial: "api/v4/events/event", as: :event)
end
