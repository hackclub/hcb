# frozen_string_literal: true

require "rails_helper"

RSpec.describe CommentPolicy, type: :policy do
  authz_equivalence do |event, user|
    hcb_code = create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) }.local_hcb_code
    report = create(:reimbursement_report, event:)
    other = create(:user)

    records = {
      "on a transaction"             => create(:comment, commentable: hcb_code, user: other),
      "on a transaction, admin only" => create(:comment, commentable: hcb_code, user: other, admin_only: true),
      "on a report"                  => create(:comment, commentable: report, user: other),
      "on the org"                   => create(:comment, commentable: event, user: other),
    }
    if user
      records["the persona's, on a transaction"] = create(:comment, commentable: hcb_code, user:)
      records["the persona's, admin only"] = create(:comment, commentable: hcb_code, user:, admin_only: true)
      records["on the persona's report"] = create(:comment, commentable: create(:reimbursement_report, event:, user:), user: other)
    end
    records
  end
end
