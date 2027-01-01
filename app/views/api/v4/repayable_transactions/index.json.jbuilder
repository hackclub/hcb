# frozen_string_literal: true

pagination_metadata(json)

json.data @transactions do |tx|
  json.partial! "api/v4/transactions/transaction", tx:
  hcb_code = tx.is_a?(Ledger::Item) ? tx.hcb_code : tx
  json.unrepaid_amount_cents @unrepaid_cents_by_hcb_code_id.fetch(hcb_code.id)
end
