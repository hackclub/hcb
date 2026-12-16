# frozen_string_literal: true

require "rails_helper"

RSpec.describe IncreaseCheckPolicy, type: :policy do
  authz_equivalence(
    org: {
      "live"        => -> { authz_org },
      "demo"        => -> { authz_org(:demo_mode) },
      # Other kinds of org, so a rule that starts to tell them apart shows.
      "transparent" => -> { authz_org(transparent: true) },
      "cards only"  => -> { authz_org(plan_type: Event::Plan::CardsOnly) },
    }
  ) do |event, user|
    records = {
      "not yet issued"       => IncreaseCheck.new(event:),
      "issued"               => IncreaseCheck.new(event:, aasm_state: "approved", column_status: "issued"),
      "in manual review"     => IncreaseCheck.new(event:, aasm_state: "approved", column_status: "manual_review"),
      "stopped"              => IncreaseCheck.new(event:, aasm_state: "approved", column_status: "stopped"),
      "rejected"             => IncreaseCheck.new(event:, aasm_state: "rejected"),
      "sent by someone else" => IncreaseCheck.new(event:, user: create(:user), aasm_state: "approved", column_status: "issued"),
    }
    # No rule looks at who sent it.
    records["sent by the persona"] = IncreaseCheck.new(event:, user:, aasm_state: "approved", column_status: "issued") if user
    records
  end

  # `check.event` is nil once the org is soft-deleted (Event is paranoid).
  it "answers like Pundit for a check whose org was deleted" do
    setup = AuthzEquivalence::Setup.new(records: ->(_event, _user) { { "on a deleted org" => IncreaseCheck.new(aasm_state: "approved", column_status: "issued") } })
    differences = %i[signed_out manager auditor admin admin_pretending].flat_map do |persona|
      authz_equivalence_differences(PunditLegacy::IncreaseCheckPolicy, described_class, persona:, setup:)
    end

    expect(differences).to be_empty, AuthzEquivalence.report(differences)
  end
end
