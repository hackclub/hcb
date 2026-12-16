# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAccountPolicy, type: :policy do
  # Callers ask whether someone may add an account to a GSuite.
  on_g_suite = %i[create? reset_password? destroy? toggle_suspension?]

  authz_equivalence(asks: { "the GSuite" => on_g_suite, "a revoked GSuite" => on_g_suite, "a GSuite, revocation due" => on_g_suite }) do |event, user|
    Flipper.enable_actor(:unmanage_gsuite_account, user) if user
    g_suite = create(:g_suite, event:)
    revoked = create(:g_suite, event:)
    revoked.association(:revocation).target = GSuite::Revocation.new(aasm_state: "revoked")
    # A revocation that's due but not carried out.
    due = create(:g_suite, event:)
    due.association(:revocation).target = GSuite::Revocation.new(aasm_state: "pending")

    records = {
      "the GSuite"                           => g_suite,
      "a revoked GSuite"                     => revoked,
      "a GSuite, revocation due"             => due,
      "an account"                           => create(:g_suite_account, g_suite:),
      "an account, revoked"                  => create(:g_suite_account, g_suite: revoked),
      "an account, revocation due"           => create(:g_suite_account, g_suite: due),
      "an account, another org, transparent" => create(:g_suite_account, g_suite: create(:g_suite, event: create(:event, is_public: true))),
    }
    # Creating an account gives no access to it.
    records["an account the persona created"] = create(:g_suite_account, g_suite: create(:g_suite), creator: user) if user
    records
  end
end
