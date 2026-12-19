# frozen_string_literal: true

# locals: (json:, disbursement:)

object_shape(json, disbursement) do
  json.memo disbursement.local_hcb_code.memo
  json.reason disbursement.name
  json.status disbursement.v4_api_state

  outgoing_hcb_code = disbursement.outgoing_disbursement.local_hcb_code
  incoming_hcb_code = disbursement.incoming_disbursement.local_hcb_code

  # `transaction_id` will eventually be deprecated
  json.transaction_id outgoing_hcb_code.public_id
  json.outgoing_transaction_id outgoing_hcb_code.public_id
  json.incoming_transaction_id incoming_hcb_code.public_id
  json.amount_cents disbursement.amount
  json.transfer_type disbursement.transfer_type

  # The repaid expense is in the destination, which the viewer may not see.
  json.repays Array(disbursement.repayment) do |repayment|
    item = repayment.repaid_ledger_item
    visible = item.hcb_code.present? && allowed_to?(:show?, item)
    json.id(visible ? item.hcb_code.public_id : nil)
    json.ledger_item_id(visible ? item.public_id : nil)
    json.amount_cents repayment.amount_cents
  end

  json.from do
    json.partial! "api/v4/events/event", event: disbursement.source_event
  end

  json.to do
    json.partial! "api/v4/events/event", event: disbursement.destination_event
  end

  json.sender do
    if disbursement.requested_by.present?
      json.partial! "api/v4/users/user", user: disbursement.requested_by
    else
      json.nil!
    end
  end

  if disbursement.card_grant.present?
    json.card_grant_id disbursement.card_grant&.public_id
  end
end
