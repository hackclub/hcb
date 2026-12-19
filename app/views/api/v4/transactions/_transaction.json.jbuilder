# frozen_string_literal: true

# locals: (json:, tx:)

# This partial is capable of rendering `HcbCode`, `CanonicalPendingTransaction`, `CanonicalTransactionGrouped`, and `Ledger::Item` instances

is_ledger = tx.is_a?(Ledger::Item)
hcb_code = case tx
           when Ledger::Item then tx.hcb_code
           when HcbCode then tx
           else tx.local_hcb_code
           end
ledger_item = is_ledger ? tx : hcb_code.ledger_item
is_cpt = tx.is_a?(CanonicalPendingTransaction)
is_hcb_code = tx.is_a?(HcbCode)
amount = transaction_amount(tx, event: @event)

object_shape(json, hcb_code, object_name: "transaction", created_at: false) do
  json.ledger_item_id is_ledger ? tx.public_id : nil
  json.date is_ledger ? tx.datetime&.to_date : tx.date
  json.amount_cents amount
  json.memo is_ledger ? tx.memo : hcb_code.memo(event: @event)
  json.has_custom_memo hcb_code.custom_memo.present?
  json.pending is_ledger ? tx.pending? : !!((is_cpt && tx.unsettled?) || (is_hcb_code && !tx.pt&.fronted? && tx.pt&.unsettled?))
  json.declined is_ledger ? ledger_item_declined?(tx) : !!((is_cpt && tx.declined?) || (is_hcb_code && tx.pt&.declined?))
  json.reversed is_ledger ? ledger_item_reversed?(tx) : !!((is_cpt && tx.raw_pending_stripe_transaction&.stripe_transaction&.dig("status") == "reversed") || (is_hcb_code && tx.stripe_reversed_by_merchant?))
  json.tags(ledger_item&.tags || []) do |tag|
    json.id tag.public_id
    json.label tag.label
    json.color tag.color
    json.emoji tag.emoji
  end
  json.code hcb_code.hcb_i1
  json.missing_receipt ledger_item.present? && ledger_item.missing_receipt?
  json.lost_receipt hcb_code.no_or_lost_receipt?
  json.appearance hcb_code.incoming_disbursement.special_appearance_name if hcb_code.incoming_disbursement&.special_appearance?

  if can_admin?(:read)
    json._debug do
      json.hcb_code hcb_code.hcb_code
    end
  end

  if allowed_to?(:show?, hcb_code)
    json.card_charge    { json.partial! "api/v4/transactions/card_charge",    hcb_code:                                                   } if hcb_code.stripe_card? || hcb_code.stripe_force_capture?
    json.donation       { json.partial! "api/v4/transactions/donation",       donation:       hcb_code.donation                           } if hcb_code.donation?
    json.expense_payout { json.partial! "api/v4/transactions/expense_payout", expense_payout: hcb_code.reimbursement_expense_payout       } if hcb_code.reimbursement_expense_payout?
    json.invoice        { json.partial! "api/v4/transactions/invoice",        invoice:        hcb_code.invoice                            } if hcb_code.invoice?
    json.check          { json.partial! "api/v4/transactions/check",          check:          hcb_code.check                              } if hcb_code.check?
    json.check          { json.partial! "api/v4/transactions/check",          check:          hcb_code.increase_check                     } if hcb_code.increase_check?
    json.transfer       { json.partial! "api/v4/transactions/disbursement",   disbursement:   hcb_code.incoming_disbursement.disbursement } if hcb_code.incoming_disbursement?
    json.transfer       { json.partial! "api/v4/transactions/disbursement",   disbursement:   hcb_code.outgoing_disbursement.disbursement } if hcb_code.outgoing_disbursement?
    json.ach_transfer   { json.partial! "api/v4/transactions/ach_transfer",   ach_transfer:   hcb_code.ach_transfer                       } if hcb_code.ach_transfer?
    json.check_deposit  { json.partial! "api/v4/transactions/check_deposit",  check_deposit:  hcb_code.check_deposit                      } if hcb_code.check_deposit?
    json.wise_transfer  { json.partial! "api/v4/transactions/wise_transfer",  wise_transfer:  hcb_code.wise_transfer                      } if hcb_code.wise_transfer?
    json.wire_transfer  { json.partial! "api/v4/transactions/wire_transfer",  wire_transfer:  hcb_code.wire                               } if hcb_code.wire?

    if (ledger_item = is_ledger ? tx : hcb_code.ledger_item)
      repaid_by = repaid_by_with_repayments(ledger_item)
      repays = repays_with_repayments(ledger_item)
      json.repayment { json.partial! "api/v4/transactions/repayment", ledger_item:, repaid_by:, repays: } if repaid_by.any? || repays.any?
    end
  end

  expand_association(json, :organization, hcb_code.event, partial: "api/v4/events/event", as: :event)
end
