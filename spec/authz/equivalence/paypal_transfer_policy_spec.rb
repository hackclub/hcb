# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaypalTransferPolicy, type: :policy do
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
      "pending"              => PaypalTransfer.new(event:),
      "approved"             => PaypalTransfer.new(event:, aasm_state: "approved"),
      "rejected"             => PaypalTransfer.new(event:, aasm_state: "rejected"),
      "sent by someone else" => PaypalTransfer.new(event:, user: create(:user)),
    }
    # No rule looks at who sent it.
    records["sent by the persona"] = PaypalTransfer.new(event:, user:) if user
    records
  end

  # `paypal_transfer.event` is nil once the org is soft-deleted (Event is paranoid).
  it "answers like Pundit for a transfer whose org was deleted" do
    setup = AuthzEquivalence::Setup.new(records: ->(_event, _user) { { "on a deleted org" => PaypalTransfer.new } })
    differences = %i[signed_out manager auditor admin admin_pretending].flat_map do |persona|
      authz_equivalence_differences(PunditLegacy::PaypalTransferPolicy, described_class, persona:, setup:)
    end

    expect(differences).to be_empty, AuthzEquivalence.report(differences)
  end
end
