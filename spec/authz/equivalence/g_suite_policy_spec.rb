# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuitePolicy, type: :policy do
  authz_equivalence do |event|
    revoked = create(:g_suite, event:, aasm_state: "verified")
    revoked.association(:revocation).target = GSuite::Revocation.new(aasm_state: "revoked")
    pending = create(:g_suite, event:, aasm_state: "verified")
    pending.association(:revocation).target = GSuite::Revocation.new(aasm_state: "pending")

    {
      "unverified"                  => create(:g_suite, event:),
      "verified"                    => create(:g_suite, event:, aasm_state: "verified"),
      "verified, revoked"           => revoked,
      "verified, revocation due"    => pending,
      "on another org, transparent" => create(:g_suite, event: create(:event, is_public: true), aasm_state: "verified"),
    }
  end
end
