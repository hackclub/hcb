# frozen_string_literal: true

require "rails_helper"

RSpec.describe WiseTransferPolicy, type: :policy do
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
      "pending"              => WiseTransfer.new(event:),
      "approved"             => WiseTransfer.new(event:, aasm_state: "approved"),
      "rejected"             => WiseTransfer.new(event:, aasm_state: "rejected"),
      "sent"                 => WiseTransfer.new(event:, aasm_state: "sent"),
      "sent by someone else" => WiseTransfer.new(event:, user: create(:user)),
    }
    # No rule looks at who sent it.
    records["sent by the persona"] = WiseTransfer.new(event:, user:) if user
    records
  end

  # `wise_transfer.event` is nil once the org is soft-deleted (Event is paranoid).
  it "answers like Pundit for a transfer whose org was deleted" do
    setup = AuthzEquivalence::Setup.new(records: ->(_event, _user) { { "on a deleted org" => WiseTransfer.new } })
    differences = %i[signed_out manager auditor admin admin_pretending].flat_map do |persona|
      authz_equivalence_differences(PunditLegacy::WiseTransferPolicy, described_class, persona:, setup:)
    end

    expect(differences).to be_empty, AuthzEquivalence.report(differences)
  end
end
