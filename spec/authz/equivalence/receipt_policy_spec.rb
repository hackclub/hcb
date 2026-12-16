# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptPolicy, type: :policy do
  authz_equivalence do |event, user|
    hcb_code = create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) }.local_hcb_code
    other = create(:user)

    records = {
      "someone else's, in the bin" => Receipt.new(user: other),
      "on a transaction"           => Receipt.new(user: other, receiptable: hcb_code),
      "on someone else's report"   => Receipt.new(user: other, receiptable: create(:reimbursement_expense, report: create(:reimbursement_report, event:))),
    }
    if user
      records["the persona's, in the bin"] = Receipt.new(user:)
      records["the persona's, on a transaction"] = Receipt.new(user:, receiptable: hcb_code)
      records["on the persona's report"] = Receipt.new(user: other, receiptable: create(:reimbursement_expense, report: create(:reimbursement_report, event:, user:)))
    end
    records
  end
end
