# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptPolicy, type: :policy do
  authz_equivalence org: -> { authz_org(:with_positive_balance) } do |event, user|
    hcb_code = create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) }.local_hcb_code
    # A ledger item's org is its primary ledger's, or that ledger's card grant's.
    item_on = ->(ledger) { create(:ledger_item).tap { Ledger::Mapping.create!(ledger:, ledger_item: it, on_primary_ledger: true) }.reload }
    other = create(:user)

    records = {
      "someone else's, in the bin" => Receipt.new(user: other),
      "on a transaction"           => Receipt.new(user: other, receiptable: hcb_code),
      "on someone else's report"   => Receipt.new(user: other, receiptable: create(:reimbursement_expense, report: create(:reimbursement_report, event:))),
      "on a ledger item"           => Receipt.new(user: other, receiptable: item_on.call(event.ledger)),
      "on a card grant's item"     => Receipt.new(user: other, receiptable: item_on.call(create(:card_grant, event:).ledger)),
      "on an unmapped ledger item" => Receipt.new(user: other, receiptable: create(:ledger_item)),
    }
    if user
      records["the persona's, in the bin"] = Receipt.new(user:)
      records["the persona's, on a transaction"] = Receipt.new(user:, receiptable: hcb_code)
      records["on the persona's report"] = Receipt.new(user: other, receiptable: create(:reimbursement_expense, report: create(:reimbursement_report, event:, user:)))
      records["the persona's, on someone else's report"] = Receipt.new(user:, receiptable: create(:reimbursement_expense, report: create(:reimbursement_report, event:)))
    end
    records
  end
end
