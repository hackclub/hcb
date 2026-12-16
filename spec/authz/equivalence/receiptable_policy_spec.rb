# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptablePolicy, type: :policy do
  authz_equivalence do |event, user|
    on_org = -> { create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) }.local_hcb_code }
    charge = ->(cardholder) { on_org.call.tap { allow(it).to receive_messages(stripe_card?: true, stripe_cardholder: cardholder) } }
    expense = lambda do |owner|
      Reimbursement::Expense.new(report: Reimbursement::Report.new(event:, user: owner)).tap { it.association(:event).target = event }
    end
    item = ->(**attrs) { Ledger::Item.new(**attrs).tap { it.association(:primary_ledger).target = event.ledger } }

    records = {
      "a transaction on the org"       => on_org.call,
      "a transaction on no org"        => create(:canonical_transaction).local_hcb_code,
      "a card charge by someone else"  => charge.call(create(:stripe_cardholder)),
      "someone else's expense"         => expense.call(create(:user)),
      "a ledger item with no HCB code" => item.call,
      "a ledger item with an HCB code" => item.call(hcb_code: create(:canonical_transaction).local_hcb_code),
    }
    if user
      records["a card charge by the persona"] = charge.call(create(:stripe_cardholder, user:))
      records["the persona's expense"] = expense.call(user)
      records["a ledger item for the persona's card charge"] = item.call(hcb_code: charge.call(create(:stripe_cardholder, user:)))
    end
    records
  end
end
