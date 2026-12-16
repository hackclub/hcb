# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAccountPolicy, type: :policy do
  # Callers ask whether someone may add an account to a GSuite.
  on_g_suite = %i[create? reset_password? destroy? toggle_suspension?]

  authz_equivalence(asks: { "the GSuite" => on_g_suite, "a revoked GSuite" => on_g_suite }) do |event, user|
    Flipper.enable_actor(:unmanage_gsuite_account, user) if user
    g_suite = create(:g_suite, event:)
    revoked = create(:g_suite, event:)
    revoked.association(:revocation).target = GSuite::Revocation.new(aasm_state: "revoked")

    {
      "the GSuite"          => g_suite,
      "a revoked GSuite"    => revoked,
      "an account"          => create(:g_suite_account, g_suite:),
      "an account, revoked" => create(:g_suite_account, g_suite: revoked),
    }
  end
end
