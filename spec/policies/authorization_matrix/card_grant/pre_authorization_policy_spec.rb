# frozen_string_literal: true

require "rails_helper"

# Who can see, fill in and decide a card grant's pre-authorization.
RSpec.describe CardGrant::PreAuthorizationPolicy, type: :policy do
  staff_and_org = %i[reader member manager parent_reader parent_member parent_manager auditor admin]
  managers = %i[manager parent_manager]
  signed_in = AuthorizationMatrix::PERSONAS - %i[signed_out]

  pre_authorization = lambda do |event, cardholder|
    CardGrant::PreAuthorization.new(card_grant: CardGrant.new(event:, user: cardholder)).tap do
      it.association(:event).target = event
      it.association(:user).target = cardholder
    end
  end

  describe "someone else's pre-authorization" do
    theirs = ->(event) { pre_authorization.call(event, create(:user)) }

    describe "show?" do
      rule_matrix :show?, record: theirs, web: staff_and_org
    end

    # The org reviews what the grantee submits, and doesn't fill it in for them.
    describe "update?" do
      rule_matrix :update?, record: theirs, web: %i[admin]
    end

    describe "clear_screenshots?" do
      rule_matrix :clear_screenshots?, record: theirs, web: %i[admin]
    end

    describe "organizer_approve?" do
      rule_matrix :organizer_approve?, record: theirs, web: managers + %i[admin]
    end

    describe "organizer_reject?" do
      rule_matrix :organizer_reject?, record: theirs, web: managers + %i[admin]
    end
  end

  describe "the persona's own pre-authorization" do
    # Signed out, there's no persona to hold the grant.
    own = ->(event, user) { pre_authorization.call(event, user || create(:user)) }

    describe "show?" do
      rule_matrix :show?, record: own, web: signed_in
    end

    describe "update?" do
      rule_matrix :update?, record: own, web: signed_in
    end

    describe "clear_screenshots?" do
      rule_matrix :clear_screenshots?, record: own, web: signed_in
    end

    # Grantees don't approve their own purchases.
    describe "organizer_approve?" do
      rule_matrix :organizer_approve?, record: own, web: managers + %i[admin]
    end

    describe "organizer_reject?" do
      rule_matrix :organizer_reject?, record: own, web: managers + %i[admin]
    end
  end

  # Event is soft-deleted, so `pre_authorization.event` is nil once its org is.
  describe "a pre-authorization whose org was deleted" do
    let(:orphan) do
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      card_grant = create(:card_grant, event:, sent_by: authz_position_user(event, :manager), pre_authorization_required: true)
      event.destroy!
      CardGrant::PreAuthorization.find_by!(card_grant_id: card_grant.id)
    end

    it "has no org" do
      expect(orphan.event).to be_nil
    end

    it "is still open to staff and the grantee, and to nobody else" do
      expect(described_class.new(orphan, user: create(:user, :make_auditor)).apply(:show?)).to be(true)
      expect(described_class.new(orphan, user: create(:user, :make_admin)).apply(:update?)).to be(true)
      expect(described_class.new(orphan, user: orphan.user).apply(:update?)).to be(true)
      expect(described_class.new(orphan, user: orphan.card_grant.sent_by).apply(:show?)).to be(false)
      expect(described_class.new(orphan, user: nil).apply(:show?)).to be(false)
    end

    # An admin can still decide it.
    %i[organizer_approve? organizer_reject?].each do |rule|
      it "still allows #{rule} for an admin" do
        admin = create(:user, :make_admin)

        expect(described_class.new(orphan, user: admin).apply(rule)).to be(true)
      end
    end
  end
end
