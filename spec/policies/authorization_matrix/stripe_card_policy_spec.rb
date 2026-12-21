# frozen_string_literal: true

require "rails_helper"

# Who can see and control a card.
RSpec.describe StripeCardPolicy, type: :policy do
  staff_and_org = %i[reader member manager parent_reader parent_member parent_manager auditor admin]
  org = %i[reader member manager parent_reader parent_member parent_manager]
  managers = %i[manager parent_manager]
  signed_in = AuthorizationMatrix::PERSONAS - %i[signed_out]

  card = lambda do |event, cardholder, **attrs|
    StripeCard.new(event:, stripe_cardholder: StripeCardholder.new(user: cardholder), stripe_status: "active", **attrs).tap do
      it.association(:user).target = cardholder
    end
  end
  frozen = { stripe_status: "inactive", initially_activated: true }

  # A user with no role anywhere, for cards held by someone other than the
  # viewer; shared by the file and found again in each example.
  let_it_be(:someone_else) { create(:user) }

  describe "a member's card, asked by someone else" do
    # The member is built once on the shared org; each example builds the card.
    let_it_be_on_org(:card_member) { |event| authz_position_user(event, :member) }
    theirs = ->(event) { card.call(event, card_member) }

    describe "show?" do
      rule_matrix :show?, record: theirs, web: staff_and_org, v4: org
    end

    describe "transactions?" do
      rule_matrix :transactions?, record: theirs, web: staff_and_org
    end

    describe "shipping?" do
      rule_matrix :shipping?, record: theirs, web: staff_and_org
    end

    describe "freeze?" do
      rule_matrix :freeze?, record: theirs, web: managers + %i[admin], v4: managers
    end

    describe "cancel?" do
      rule_matrix :cancel?, record: theirs, web: managers + %i[admin], v4: managers
    end

    # Card numbers are for the cardholder alone: not managers, not staff.
    describe "ephemeral_keys?" do
      rule_matrix :ephemeral_keys?, record: theirs, web: [], v4: []
    end

    describe "ephemeral_keys? with admin tokens" do
      rule_matrix :ephemeral_keys?, record: theirs, v4_scopes: "read write admin:read admin:write", v4: []
    end

    describe "activate?" do
      rule_matrix :activate?, record: theirs, web: %i[admin], v4: []
    end

    describe "activate? with an admin:write token" do
      rule_matrix :activate?, record: theirs, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
    end

    describe "enable_cash_withdrawal?" do
      rule_matrix :enable_cash_withdrawal?, record: theirs, web: %i[admin], v4: []
    end

    describe "enable_cash_withdrawal? with an admin:write token" do
      rule_matrix :enable_cash_withdrawal?, record: theirs, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
    end

    describe "enable_cash_withdrawal? with an admin:read token" do
      rule_matrix :enable_cash_withdrawal?, record: theirs, v4_scopes: "read write admin:read", v4: []
    end

    describe "defrost? when the cardholder froze it" do
      rule_matrix :defrost?, record: ->(event) { authz_position_user(event, :member).then { card.call(event, it, **frozen, last_frozen_by: it) } },
                             web: managers + %i[admin]
    end

    describe "defrost? when the cardholder is locked" do
      rule_matrix :defrost?, record: ->(event) { card.call(event, authz_position_user(event, :member).tap { it.update!(locked_at: Time.current) }, **frozen) },
                             web: []
    end
  end

  describe "index?" do
    rule_matrix :index?, record: ->(_event) { StripeCard.all }, web: %i[auditor admin]
  end

  # Signed out, there's no persona to hold the card, so someone else does.
  describe "the persona's own card" do
    members = %i[member manager parent_manager admin]

    # Holding the card isn't enough to open its page: that takes the org
    # (a grant's card is the exception, below).
    describe "show?" do
      rule_matrix :show?, record: ->(event, user) { card.call(event, user || someone_else) }, web: staff_and_org
    end

    describe "shipping?" do
      rule_matrix :shipping?, record: ->(event, user) { card.call(event, user || someone_else) }, web: staff_and_org
    end

    describe "freeze?" do
      rule_matrix :freeze?, record: ->(event, user) { card.call(event, user || someone_else) }, web: members
    end

    describe "activate?" do
      rule_matrix :activate?, record: ->(event, user) { card.call(event, user || someone_else) }, web: members
    end

    # Having held the card is enough here, whatever became of the org role.
    describe "transactions?" do
      rule_matrix :transactions?, record: ->(event, user) { card.call(event, user || someone_else) }, web: signed_in
    end

    describe "ephemeral_keys?" do
      rule_matrix :ephemeral_keys?, record: ->(event, user) { card.call(event, user || someone_else) }, web: signed_in, v4: signed_in
    end

    # Frozen by a manager or staff: defrost? is theirs to answer.
    describe "defrost? when someone else froze it" do
      rule_matrix :defrost?, record: ->(event, user) { card.call(event, user || someone_else, **frozen, last_frozen_by: create(:user)) },
                             web: managers + %i[admin], v4: managers
    end
  end

  describe "a financially frozen org" do
    frozen_org = -> { authz_org(financially_frozen: true) }

    describe "defrost? their own card" do
      rule_matrix :defrost?, record: ->(event, user) { card.call(event, user || someone_else, **frozen, last_frozen_by: user) }, org: frozen_org, web: []
    end

    describe "defrost? with admin tokens" do
      rule_matrix :defrost?, record: ->(event, user) { card.call(event, user || someone_else, **frozen) }, org: frozen_org,
                             v4_scopes: "read write admin:read admin:write", v4: []
    end

    describe "activate? their own card" do
      rule_matrix :activate?, record: ->(event, user) { card.call(event, user || someone_else) }, org: frozen_org, web: []
    end
  end

  describe "a card grant's card" do
    grant_card = ->(event, user, **attrs) { card.call(event, user, **attrs, card_grant: CardGrant.new(event:, user:)) }

    describe "held by someone else" do
      describe "show?" do
        rule_matrix :show?, record: ->(event) { grant_card.call(event, someone_else) }, web: staff_and_org
      end

      describe "freeze?" do
        rule_matrix :freeze?, record: ->(event) { grant_card.call(event, someone_else) }, web: managers + %i[admin], v4: managers
      end

      describe "defrost?" do
        rule_matrix :defrost?, record: ->(event) { grant_card.call(event, someone_else, **frozen) }, web: managers + %i[admin]
      end
    end

    # Grantees needn't belong to the org.
    describe "held by the persona" do
      describe "show?" do
        rule_matrix :show?, record: ->(event, user) { grant_card.call(event, user || someone_else) }, web: signed_in
      end

      describe "freeze?" do
        rule_matrix :freeze?, record: ->(event, user) { grant_card.call(event, user || someone_else) }, web: signed_in
      end

      # Freezing is as far as a grantee goes: only the org cancels or renames.
      describe "cancel?" do
        rule_matrix :cancel?, record: ->(event, user) { grant_card.call(event, user || someone_else) }, web: %i[member manager parent_manager admin]
      end

      describe "ephemeral_keys? before the pre-authorization is approved" do
        rule_matrix :ephemeral_keys?, web: [], v4: [], record: lambda { |event, user|
          holder = user || someone_else
          card.call(event, holder, card_grant: CardGrant.new(event:, user: holder, pre_authorization: CardGrant::PreAuthorization.new))
        }
      end
    end
  end

  # Event is soft-deleted, so `card.event` is nil once its org is.
  describe "a card whose org was deleted" do
    # Held by a member of the org, and frozen by someone else.
    let_it_be(:orphan) do
      event = create(:event)
      cardholder = create(:stripe_cardholder, user: authz_position_user(event, :member))
      id = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: cardholder, stripe_status: "inactive", initially_activated: true,
                                                 last_frozen_by: create(:user)).id
      event.destroy!
      StripeCard.find(id)
    end

    it "has no org" do
      expect(orphan.event).to be_nil
    end

    it "is still visible to auditors, and to nobody outside staff" do
      expect(described_class.new(orphan, user: create(:user, :make_auditor)).apply(:show?)).to be(true)
      expect(described_class.new(orphan, user: create(:user)).apply(:show?)).to be(false)
      expect(described_class.new(orphan, user: nil).apply(:show?)).to be(false)
    end

    it "can't be frozen, canceled or renamed by its cardholder" do
      policy = described_class.new(orphan, user: orphan.user)

      expect([policy.apply(:freeze?), policy.apply(:defrost?), policy.apply(:cancel?), policy.apply(:update?)]).to all(be(false))
    end

    # An admin can still control the card.
    %i[freeze? defrost? cancel? update? edit?].each do |rule|
      it "still lets an admin #{rule.to_s.delete_suffix("?")} it" do
        expect(described_class.new(orphan, user: create(:user, :make_admin)).apply(rule)).to be(true)
      end
    end
  end
end
