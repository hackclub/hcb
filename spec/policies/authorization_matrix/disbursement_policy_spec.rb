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

    # Moving money needs admin:write in v4; admin:read lets staff look, not send.
    describe "create? with an admin:write token" do
      rule_matrix :create?, record: from_org, v4_scopes: "read write admin:write",
                            v4: %i[manager parent_manager admin admin_pretending]
    end

    describe "create? with an admin:read token" do
      rule_matrix :create?, record: from_org, v4_scopes: "read write admin:read",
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

    # Anyone can repay a transparent org, signed in or not.
    describe "repay?" do
      rule_matrix :repay?, record: ->(event, user) { build(:disbursement, source_event: authz_managed_org(user), event:) },
                           org: -> { authz_org(transparent: true) },
                           web: AuthorizationMatrix::PERSONAS, v4: AuthorizationMatrix::PERSONAS
    end
  end

  # Public isn't enough: a frozen org doesn't take transfers from outsiders.
  describe "sending into a transparent but frozen org" do
    rule_matrix :create?, record: ->(event, user) { build(:disbursement, source_event: authz_managed_org(user), event:) },
                          org: -> { authz_org(transparent: true, financially_frozen: true) },
                          web: %i[manager parent_manager admin],
                          v4: %i[manager parent_manager]
  end

  # A plan with unrestricted disbursements lets its managers send into any org,
  # even a private one they hold no role on. The plan checked is the sender's.
  describe "sending into the org from an org with unrestricted disbursements" do
    signed_in = AuthorizationMatrix::PERSONAS - %i[signed_out]

    describe "when the persona manages the sending org" do
      rule_matrix :create?, record: ->(event, user) { build(:disbursement, source_event: authz_managed_org(user, plan_type: Event::Plan::SalaryAccount), event:) },
                            web: signed_in, v4: signed_in
    end

    describe "when the persona only reads the sending org" do
      read_only_source = lambda do |event, user|
        source = create(:event, plan_type: Event::Plan::SalaryAccount)
        authz_accept(create(:organizer_position, event: source, user:, role: :reader)) if user
        build(:disbursement, source_event: source, event:)
      end

      rule_matrix :create?, record: read_only_source, web: %i[admin], v4: []
    end
  end
end
