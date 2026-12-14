# frozen_string_literal: true

require "rails_helper"

# Transfers between orgs need a role on both sides. Personas hold their role on
# one org; the other side is an org they manage, so only the org under test
# can refuse.
RSpec.describe DisbursementPolicy, type: :policy do
  describe "sending from the org" do
    from_org = ->(event, user) { build(:disbursement, source_event: event, event: authz_managed_org(user)) }

    describe "create?" do
      rule_matrix :create?, record: from_org,
                            web: %i[manager parent_manager admin],
                            v4: %i[manager parent_manager]
    end

    describe "new?" do
      rule_matrix :new?, record: from_org,
                         web: %i[reader member manager parent_reader parent_member parent_manager auditor admin],
                         v4: %i[reader member manager parent_reader parent_member parent_manager]
    end
  end

  describe "sending into the org" do
    into_org = ->(event, user) { build(:disbursement, source_event: authz_managed_org(user), event:) }

    describe "create?" do
      rule_matrix :create?, record: into_org,
                            web: %i[manager parent_manager admin],
                            v4: %i[manager parent_manager]
    end

    describe "repay?" do
      rule_matrix :repay?, record: into_org,
                           web: %i[reader member manager parent_reader parent_member parent_manager admin],
                           v4: %i[reader member manager parent_reader parent_member parent_manager]
    end
  end

  describe "sending into a transparent org" do
    # Anyone who manages the sending org can send to a transparent one.
    signed_in = AuthorizationMatrix::PERSONAS - %i[signed_out]

    rule_matrix :create?, record: ->(event, user) { build(:disbursement, source_event: authz_managed_org(user), event:) },
                          org: -> { authz_org(transparent: true) },
                          web: signed_in, v4: signed_in
  end
end
