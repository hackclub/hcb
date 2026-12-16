# frozen_string_literal: true

require "rails_helper"

RSpec.describe WirePolicy, type: :policy do
  authz_equivalence(
    org: {
      "live"        => -> { authz_org },
      "demo"        => -> { authz_org(:demo_mode) },
      # Other kinds of org, so a rule that starts to tell them apart shows.
      "transparent" => -> { authz_org(transparent: true) },
      "cards only"  => -> { authz_org(plan_type: Event::Plan::CardsOnly) },
    }
  ) do |event, user|
    paying_out = ->(reporter) { Wire.new(event:).tap { it.association(:reimbursement_payout_holding).target = Reimbursement::PayoutHolding.new(report: Reimbursement::Report.new(user: reporter)) } }

    records = {
      "pending"                          => Wire.new(event:),
      "approved"                         => Wire.new(event:, aasm_state: "approved"),
      "rejected"                         => Wire.new(event:, aasm_state: "rejected"),
      "deposited"                        => Wire.new(event:, aasm_state: "deposited"),
      "failed"                           => Wire.new(event:, aasm_state: "failed"),
      "sent by someone else"             => Wire.new(event:, user: create(:user)),
      "paying out someone else's report" => paying_out.call(create(:user)),
    }
    if user
      # No rule looks at who sent it.
      records["sent by the persona"] = Wire.new(event:, user:)
      records["paying out the persona's report"] = paying_out.call(user)
    end
    records
  end

  # `wire.event` is nil once the org is soft-deleted (Event is paranoid).
  it "answers like Pundit for a wire whose org was deleted" do
    setup = AuthzEquivalence::Setup.new(records: ->(_event, _user) { { "on a deleted org" => Wire.new } })
    differences = %i[signed_out manager auditor admin admin_pretending].flat_map do |persona|
      authz_equivalence_differences(PunditLegacy::WirePolicy, described_class, persona:, setup:)
    end

    expect(differences).to be_empty, AuthzEquivalence.report(differences)
  end
end
