# frozen_string_literal: true

# locals: (json:, invoice:)

object_shape(json, invoice) do
  json.status invoice.state_text
  json.to invoice.sponsor.name
  json.amount_due invoice.amount_due
  if allowed_to?(:show_in_v4?, invoice)
    json.memo invoice.memo
    json.due_date invoice.due_date
    json.item_amount invoice.item_amount
    json.item_description invoice.item_description
    json.sponsor_id invoice.sponsor_id
  end
end
