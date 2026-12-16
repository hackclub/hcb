# frozen_string_literal: true

require "rails_helper"

RSpec.describe CommentPolicy, type: :policy do
  # The org needs a balance for the transfer. A report's thread only reaches the
  # org's (and its parent's) team when the org has a team of its own.
  authz_equivalence org: {
    "with a team"  => -> { authz_org(:with_positive_balance).tap { create(:organizer_position, event: it) } },
    "with no team" => -> { authz_org(:with_positive_balance) },
  } do |event, user|
    hcb_code = create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) }.local_hcb_code
    ledger_item = create(:ledger_item).tap { create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: it) }
    report = create(:reimbursement_report, event:)
    transfer = create(:ach_transfer, event:)
    other = create(:user)

    records = {
      "on a transaction"             => create(:comment, commentable: hcb_code, user: other),
      "on a transaction, admin only" => create(:comment, commentable: hcb_code, user: other, admin_only: true),
      "on a ledger item"             => create(:comment, commentable: ledger_item, user: other),
      "on a report"                  => create(:comment, commentable: report, user: other),
      "on the org"                   => create(:comment, commentable: event, user: other),
      # Anything else (a transfer, a card grant) is the org's own team only, not its parent's.
      "on a transfer"                => create(:comment, commentable: transfer, user: other),
      "on a transfer, admin only"    => create(:comment, commentable: transfer, user: other, admin_only: true),
    }
    if user
      records["the persona's, on a transaction"] = create(:comment, commentable: hcb_code, user:)
      records["the persona's, admin only"] = create(:comment, commentable: hcb_code, user:, admin_only: true)
      records["the persona's, on a ledger item"] = create(:comment, commentable: ledger_item, user:)
      records["on the persona's report"] = create(:comment, commentable: create(:reimbursement_report, event:, user:), user: other)
      records["the persona's, on a transfer"] = create(:comment, commentable: transfer, user:)
      records["the persona's, on the org"] = create(:comment, commentable: event, user:)
    end
    records
  end
end
