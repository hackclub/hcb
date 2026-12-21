# frozen_string_literal: true

require "rails_helper"

# Transfers between orgs need a role on both sides. Personas hold their role on
# one org; the other side is an org they manage, so only the org under test
# can refuse.
RSpec.describe DisbursementPolicy, type: :policy do
  signed_in = AuthorizationMatrix::PERSONAS - %i[signed_out]
  into_org = ->(event, user) { build(:disbursement, source_event: authz_managed_org(user), event:) }
  managers = %i[manager parent_manager]
  readers = %i[reader member manager parent_reader parent_member parent_manager]
  staff = %i[auditor admin admin_pretending]
  transparent = -> { authz_org(transparent: true) }

  describe "sending from the org" do
    from_org = ->(event, user) { build(:disbursement, source_event: event, event: authz_managed_org(user)) }

    describe "create?" do
      rule_matrix :create?, record: from_org,
                            web: managers + %i[admin], v4: managers
    end

    # Moving money needs admin:write in v4; admin:read lets staff look, not send.
    describe "create? with an admin:write token" do
      rule_matrix :create?, record: from_org, v4_scopes: "read write admin:write",
                            v4: managers + %i[admin admin_pretending]
    end

    describe "create? with an admin:read token" do
      rule_matrix :create?, record: from_org, v4_scopes: "read write admin:read",
                            v4: managers
    end

    describe "new?" do
      rule_matrix :new?, record: from_org,
                         web: readers + %i[auditor admin], v4: readers
    end
  end

  describe "sending into the org" do
    describe "create?" do
      rule_matrix :create?, record: into_org,
                            web: managers + %i[admin], v4: managers
    end

    describe "repay?" do
      rule_matrix :repay?, record: into_org,
                           web: readers + %i[admin], v4: readers
    end
  end

  describe "sending into a transparent org" do
    # Anyone who manages the sending org can send to a transparent one.
    describe "create?" do
      rule_matrix :create?, record: into_org, org: transparent,
                            web: signed_in, v4: signed_in
    end

    # Its ledger is public, so the rule has nothing to hide, signed in or not.
    describe "repay?" do
      rule_matrix :repay?, record: into_org, org: transparent,
                           web: AuthorizationMatrix::PERSONAS, v4: AuthorizationMatrix::PERSONAS
    end
  end

  # Transparent isn't enough (Event#accepts_public_transfers?): a hidden, demo
  # or frozen org takes transfers from its own managers only, like a private one.
  {
    "hidden"             => { hidden_at: Time.current },
    "in demo mode"       => { demo_mode: true },
    "financially frozen" => { financially_frozen: true },
  }.each do |state, attributes|
    describe "sending into a transparent org that is #{state}" do
      closed = -> { authz_org(transparent: true, **attributes) }

      describe "create?" do
        rule_matrix :create?, record: into_org, org: closed,
                              web: managers + %i[admin], v4: managers
      end

      describe "repay?" do
        rule_matrix :repay?, record: into_org, org: closed,
                             web: readers + %i[admin], v4: readers
      end
    end
  end

  # A plan with unrestricted disbursements lets its managers send into any org,
  # even a private one they hold no role on. The plan checked is the sender's.
  describe "sending into the org from an org with unrestricted disbursements" do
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

  describe "sending into an org whose plan has unrestricted transfers" do
    # The plan that counts is the sender's, not the receiver's.
    rule_matrix :create?, record: into_org, org: -> { authz_org(plan_type: Event::Plan::SalaryAccount) },
                          web: managers + %i[admin], v4: managers
  end

  describe "without a source org" do
    # The blank transfer form. It may render (new?), but nothing can be
    # created from it, not even by an admin or into a transparent org.
    no_source = ->(event) { build(:disbursement, source_event: nil, event:) }

    describe "create?" do
      rule_matrix :create?, record: no_source, web: [], v4: []
    end

    describe "create? into a transparent org" do
      rule_matrix :create?, record: no_source, org: transparent, web: [], v4: []
    end

    describe "new?" do
      rule_matrix :new?, record: no_source,
                         web: readers + %i[auditor admin], v4: readers
    end
  end

  describe "without a destination org" do
    # The form before a destination is picked: only the sending side is checked.
    no_destination = ->(event) { build(:disbursement, source_event: event, event: nil) }

    describe "create?" do
      rule_matrix :create?, record: no_destination,
                            web: managers + %i[admin], v4: managers
    end

    describe "new?" do
      rule_matrix :new?, record: no_destination,
                         web: readers + %i[auditor admin], v4: readers
    end

    describe "repay?" do
      rule_matrix :repay?, record: no_destination, web: [], v4: []
    end
  end

  describe "with no orgs at all (the org search behind the form)" do
    # disbursements#event_search asks new? of an empty transfer.
    rule_matrix :event_search?, record: ->(_event) { Disbursement.new },
                                web: AuthorizationMatrix::PERSONAS, v4: AuthorizationMatrix::PERSONAS
  end

  # Moving the money is staff-only, whatever the viewer's role on either org,
  # and in v4 needs a token with admin:write.
  describe "staff actions" do
    on_both_orgs = ->(event, user) { create(:disbursement, source_event: authz_managed_org(user), event:) }

    %i[approve? reject? mark_fulfilled? cancel? set_transaction_categories?].each do |rule|
      describe rule.to_s do
        rule_matrix rule, record: on_both_orgs, web: %i[admin], v4: []
      end
    end

    describe "approve? with an admin:read token" do
      rule_matrix :approve?, record: on_both_orgs, personas: staff, v4: [], v4_scopes: "read write admin:read"
    end

    describe "approve? with an admin:write token" do
      rule_matrix :approve?, record: on_both_orgs, personas: staff, v4: %i[admin admin_pretending], v4_scopes: "read write admin:write"
    end

    describe "approve? with a token for another resource's admin scope" do
      rule_matrix :approve?, record: on_both_orgs, personas: staff, v4: [], v4_scopes: "read write admin:comments:write"
    end

    describe "approve? with an admin scope for the controller's own resource" do
      rule_matrix :approve?, record: on_both_orgs, personas: staff, v4: %i[admin admin_pretending],
                             v4_scopes: "read write admin:disbursements:write", v4_resource: :disbursements
    end
  end

  describe "transfer_confirmation_letter?" do
    # Asked of the receiving org only. Everyone manages the sending org, so
    # a rule that also let the sender's people in would fail here.
    rule_matrix :transfer_confirmation_letter?, record: ->(event, user) { create(:disbursement, source_event: authz_managed_org(user), event:) },
                                                web: readers + %i[auditor admin], v4: readers
  end

  describe "show?" do
    # Signed-out viewers never get here: the rule calls `user.auditor?` on nil.
    rule_matrix :show?, record: ->(event, user) { create(:disbursement, source_event: authz_managed_org(user), event:) },
                        personas: signed_in, web: %i[auditor admin], v4: []
  end

  # Last: one org each shared persona user manages, for authz_managed_org.
  authz_share_managed_orgs({})
end
