# frozen_string_literal: true

# locals: (json:, ledger_item:, repaid_by:, repays:)

# Each side is [transaction, repayment] pairs. The other transaction can be in
# an organization the viewer can't see (a transfer from elsewhere), so its id
# is only shown when visible. The amount is always shown: it's part of this
# transaction's own repayment.
side = lambda do |pairs|
  json.array! pairs do |(item, repayment)|
    visible = item.hcb_code.present? && allowed_to?(:show?, item)
    json.id(visible ? item.hcb_code.public_id : nil)
    json.ledger_item_id(visible ? item.public_id : nil)
    json.transfer item.linked_object_type.in?(["Disbursement::Outgoing", "Disbursement::Incoming"])
    json.amount_cents repayment.amount_cents
  end
end

json.repaid_by { side.call(repaid_by) }
json.repays { side.call(repays) }
# What's left to repay of an expense, from the repayments above (as
# `Repayment.unrepaid_cents_by_item`, without the query). Null for money in.
json.unrepaid_amount_cents(ledger_item.amount_cents.negative? ? [-ledger_item.amount_cents - repaid_by.sum { |(_, r)| r.amount_cents }, 0].max : nil)
