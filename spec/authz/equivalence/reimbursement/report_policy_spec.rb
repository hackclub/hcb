# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::ReportPolicy, type: :policy do
  authz_equivalence(org: {
                      "private"                   => -> { authz_org },
                      "reviewer selection on"     => -> { authz_org(reimbursement_reviewer_selection: "optional") },
                      "demo"                      => -> { authz_org(:demo_mode) },
                      "public reimbursement page" => -> { authz_org(public_reimbursement_page_enabled: true) },
                      "financially frozen"        => -> { authz_org(financially_frozen: true) },
                    }) do |event, user|
    other = create(:user)
    report = ->(owner, state = "draft", **attrs) { Reimbursement::Report.new(event:, user: owner, aasm_state: state, **attrs) }
    records = {
      "someone else's draft"                => report.call(other),
      "someone else's submitted"            => report.call(other, "submitted"),
      "someone else's approved"             => report.call(other, "reimbursement_approved"),
      "someone else's rejected"             => report.call(other, "rejected"),
      "someone else's reimbursed"           => report.call(other, "reimbursed"),
      "someone else's, mismatched currency" => report.call(other).tap { allow(it).to receive(:mismatched_currency?).and_return(true) },
    }
    if user
      records["the persona's draft"] = report.call(user)
      records["the persona's submitted"] = report.call(user, "submitted")
      records["the persona's rejected"] = report.call(user, "rejected")
      records["the persona's, mismatched currency"] = report.call(user).tap { allow(it).to receive(:mismatched_currency?).and_return(true) }
      records["the persona's card grant draft"] =
        report.call(user, card_grant: CardGrant.new(event:)).tap { allow(it).to receive(:card_grant_id).and_return(1) }
      # Saved without an org, as from email, SMS or Discord.
      records["the persona's, no org"] = create(:reimbursement_report, user:, event: nil)
      records["the persona's, no org, moving here"] = create(:reimbursement_report, user:, event: nil).tap { it.event = event }
    end
    records
  end
end
