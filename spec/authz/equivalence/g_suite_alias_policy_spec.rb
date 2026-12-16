# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAliasPolicy, type: :policy do
  authz_equivalence do |event|
    account = create(:g_suite_account, g_suite: create(:g_suite, event:))
    { "an alias" => create(:g_suite_alias, g_suite_account: account) }
  end
end
