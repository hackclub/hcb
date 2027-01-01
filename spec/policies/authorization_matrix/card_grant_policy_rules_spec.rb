# frozen_string_literal: true

require "rails_helper"

# Who can see, spend from and manage a card grant. create? is in
# card_grant_policy_spec.rb.
RSpec.describe CardGrantPolicy, type: :policy do
  staff_and_org = %i[reader member manager parent_reader parent_member parent_manager auditor admin]
  org = %i[reader member manager parent_reader parent_member parent_manager]
  managers = %i[manager parent_manager]
  members = %i[member manager parent_manager]
  signed_in = AuthorizationMatrix::PERSONAS - %i[signed_out]

  with_card_grants = -> { authz_org(plan_type: Event::Plan::HackClubAffiliate).tap { create(:card_grant_setting, event: it) } }

  # Sent by a manager of the org, to someone outside it unless `user:` says otherwise.
  def grant_on(event, user: create(:user), sent_by: authz_position_user(event, :manager), **attrs)
    CardGrant.new(event:, sent_by:, user:, **attrs)
  end

  describe "a grant to someone else" do
    theirs = ->(event) { grant_on(event) }
    canceled = ->(event) { grant_on(event, status: :canceled) }

    describe "show?" do
      rule_matrix :show?, record: theirs, org: with_card_grants, web: staff_and_org, v4: org
    end

    describe "spending? on a private org" do
      rule_matrix :spending?, record: theirs, org: with_card_grants, web: staff_and_org
    end

    describe "spending? on a transparent org" do
      rule_matrix :spending?, record: theirs, web: AuthorizationMatrix::PERSONAS,
                              org: -> { authz_org(transparent: true, plan_type: Event::Plan::HackClubAffiliate).tap { create(:card_grant_setting, event: it) } }
    end

    describe "spending? on a transparent org in demo mode" do
      rule_matrix :spending?, record: theirs, web: staff_and_org,
                              org: -> { authz_org(:demo_mode, transparent: true, plan_type: Event::Plan::HackClubAffiliate).tap { create(:card_grant_setting, event: it) } }
    end

    describe "new?" do
      rule_matrix :new?, record: ->(event) { CardGrant.new(event:) }, org: with_card_grants, web: org + %i[admin]
    end

    # The settings pages are read-only for members and auditors: saving is update?.
    describe "edit_purpose?" do
      rule_matrix :edit_purpose?, record: theirs, org: with_card_grants, web: members + %i[auditor admin]
    end

    describe "view_email?" do
      rule_matrix :view_email?, record: theirs, org: with_card_grants, web: members + %i[auditor admin]
    end

    describe "search_by_email?" do
      rule_matrix :search_by_email?, record: theirs, org: with_card_grants, web: members + %i[auditor admin]
    end

    describe "update?" do
      rule_matrix :update?, record: theirs, org: with_card_grants, web: managers + %i[admin]
    end

    describe "withdraw?" do
      rule_matrix :withdraw?, record: theirs, org: with_card_grants, web: managers + %i[admin]
    end

    describe "topup?" do
      rule_matrix :topup?, record: theirs, org: with_card_grants, web: managers + %i[admin], v4: managers
    end

    # Topping up moves money: admin:write in v4, and admin:read isn't enough.
    describe "topup? with an admin:write token" do
      rule_matrix :topup?, record: theirs, org: with_card_grants, v4_scopes: "read write admin:write", v4: managers + %i[admin admin_pretending]
    end

    describe "topup? with an admin:read token" do
      rule_matrix :topup?, record: theirs, org: with_card_grants, v4_scopes: "read write admin:read", v4: managers
    end

    describe "topup? once the grant is canceled" do
      rule_matrix :topup?, record: canceled, org: with_card_grants, web: []
    end

    describe "cancel?" do
      rule_matrix :cancel?, record: theirs, org: with_card_grants, web: managers + %i[admin], v4: managers
    end

    # A repeat is a quiet success.
    describe "cancel? once the grant is canceled" do
      rule_matrix :cancel?, record: canceled, org: with_card_grants, web: managers + %i[admin], v4: managers
    end

    describe "cancel? once the grant has expired" do
      rule_matrix :cancel?, record: ->(event) { grant_on(event, status: :expired) }, org: with_card_grants, web: [], v4: []
    end

    # Issuing the card is the grantee's step; only admins can do it for them.
    describe "activate?" do
      rule_matrix :activate?, record: theirs, org: with_card_grants, web: %i[admin], v4: []
    end

    describe "activate? with an admin:write token" do
      rule_matrix :activate?, record: theirs, org: with_card_grants, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
    end

    describe "convert_to_reimbursement_report?" do
      rule_matrix :convert_to_reimbursement_report?, record: theirs, org: with_card_grants, web: managers + %i[admin]
    end

    describe "disable_pre_authorization? when it's required" do
      rule_matrix :disable_pre_authorization?, record: ->(event) { grant_on(event, pre_authorization_required: true) }, org: with_card_grants,
                                               web: managers + %i[admin]
    end

    # Unlike the other changes, this one doesn't need the grant to be active.
    describe "disable_pre_authorization? once the grant is canceled" do
      rule_matrix :disable_pre_authorization?, record: ->(event) { grant_on(event, pre_authorization_required: true, status: :canceled) }, org: with_card_grants,
                                               web: managers + %i[admin]
    end

    describe "disable_pre_authorization? when it isn't required" do
      rule_matrix :disable_pre_authorization?, record: theirs, org: with_card_grants, web: []
    end
  end

  # Sending a grant doesn't make it yours.
  describe "a grant the persona sent to someone else" do
    sent = ->(event, user) { grant_on(event, sent_by: user || create(:user)) }

    describe "activate?" do
      rule_matrix :activate?, record: sent, org: with_card_grants, web: %i[admin]
    end

    describe "cancel?" do
      rule_matrix :cancel?, record: sent, org: with_card_grants, web: managers + %i[admin]
    end
  end

  # Signed out, there's no persona to hold the grant, so someone else does.
  describe "the persona's own grant" do
    own = ->(event, user) { grant_on(event, user: user || create(:user)) }
    with_pre_authorization = ->(state) { ->(event, user) { grant_on(event, user: user || create(:user), pre_authorization: CardGrant::PreAuthorization.new(aasm_state: state)) } }

    # Grantees needn't belong to the org.
    describe "show?" do
      rule_matrix :show?, record: own, org: with_card_grants, web: signed_in, v4: signed_in
    end

    describe "cancel?" do
      rule_matrix :cancel?, record: own, org: with_card_grants, web: signed_in
    end

    # Grantees spend the money; they don't add to it.
    describe "topup?" do
      rule_matrix :topup?, record: own, org: with_card_grants, web: managers + %i[admin], v4: managers
    end

    describe "activate?" do
      rule_matrix :activate?, record: own, org: with_card_grants, web: signed_in, v4: signed_in
    end

    describe "activate? once the grant is canceled" do
      rule_matrix :activate?, record: ->(event, user) { grant_on(event, user: user || create(:user), status: :canceled) }, org: with_card_grants, web: []
    end

    describe "activate? before the pre-authorization is submitted" do
      rule_matrix :activate?, record: with_pre_authorization.call("draft"), org: with_card_grants, web: %i[admin], v4: []
    end

    describe "activate? when the pre-authorization was rejected" do
      rule_matrix :activate?, record: with_pre_authorization.call("rejected"), org: with_card_grants, web: %i[admin]
    end

    describe "activate? once the pre-authorization is approved" do
      rule_matrix :activate?, record: with_pre_authorization.call("approved"), org: with_card_grants, web: signed_in
    end

    describe "convert_to_reimbursement_report?" do
      rule_matrix :convert_to_reimbursement_report?, record: own, org: with_card_grants, web: signed_in
    end

    describe "convert_to_reimbursement_report? when the org turned conversions off" do
      rule_matrix :convert_to_reimbursement_report?, record: own, web: [],
                                                     org: -> { authz_org(plan_type: Event::Plan::HackClubAffiliate).tap { create(:card_grant_setting, event: it, reimbursement_conversions_enabled: false) } }
    end
  end

  # Event is soft-deleted, so `card_grant.event` is nil once its org is.
  describe "a grant whose org was deleted" do
    let(:orphan) do
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      id = create(:card_grant, event:, sent_by: authz_position_user(event, :manager), pre_authorization_required: true).id
      event.destroy!
      CardGrant.find(id)
    end

    it "has no org" do
      expect(orphan.event).to be_nil
    end

    it "is still visible to auditors and its grantee, and to nobody else" do
      expect(described_class.new(orphan, user: create(:user, :make_auditor)).apply(:show?)).to be(true)
      expect(described_class.new(orphan, user: orphan.user).apply(:show?)).to be(true)
      expect(described_class.new(orphan, user: create(:user)).apply(:show?)).to be(false)
      expect(described_class.new(orphan, user: nil).apply(:show?)).to be(false)
    end

    it "can't be managed by whoever sent it" do
      policy = described_class.new(orphan, user: orphan.sent_by)

      expect([policy.apply(:update?), policy.apply(:topup?), policy.apply(:withdraw?), policy.apply(:cancel?), policy.apply(:disable_pre_authorization?)]).to all(be(false))
    end

    # An admin can still cancel or change the grant.
    %i[cancel? update? edit? topup? withdraw? toggle_one_time_use? permit_merchant? disable_pre_authorization?].each do |rule|
      it "still allows #{rule} for an admin" do
        admin = create(:user, :make_admin)

        expect(described_class.new(orphan, user: admin).apply(rule)).to be(true)
      end
    end
  end
end
