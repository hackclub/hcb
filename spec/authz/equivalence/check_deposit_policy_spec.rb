# frozen_string_literal: true

require "rails_helper"

RSpec.describe CheckDepositPolicy, type: :policy do
  authz_equivalence(
    org: {
      "live"                   => -> { authz_org },
      "demo"                   => -> { authz_org(:demo_mode) },
      "without check deposits" => -> { authz_org(plan_type: Event::Plan::SpendOnly) },
      # Other kinds of org, so a rule that starts to tell them apart shows.
      "transparent"            => -> { authz_org(transparent: true) },
      "pending"                => -> { authz_org(aasm_state: "pending") },
    },
  ) do |event, user|
    records = { "someone else's" => CheckDeposit.new(event:, created_by: create(:user)) }
    records["the persona's"] = CheckDeposit.new(event:, created_by: user) if user
    records
  end

  # `check_deposit.event` is nil once the org is soft-deleted (Event is paranoid).
  # Only the rules asked of a deposit that was looked up are compared.
  it "answers like Pundit for a deposit whose org was deleted" do
    setup = AuthzEquivalence::Setup.new(
      records: ->(_event, user) { { "on a deleted org" => CheckDeposit.new(created_by: user) } },
      asks: { "on a deleted org" => %i[show? view_image? toggle_fronted?] }
    )
    differences = %i[signed_out manager auditor admin admin_pretending].flat_map do |persona|
      authz_equivalence_differences(PunditLegacy::CheckDepositPolicy, described_class, persona:, setup:)
    end

    expect(differences).to be_empty, AuthzEquivalence.report(differences)
  end
end
