# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApplicationPolicy do
  def policy_class(&block)
    Class.new(described_class) do
      def self.name = "TestPolicy"
      class_eval(&block) if block
    end
  end

  describe "rules" do
    it "raises for a rule the policy doesn't have, instead of denying" do
      policy = policy_class { def show? = true }.new(nil, user: nil)

      %i[index? create? manage? destroy? shwo?].each do |rule|
        expect { policy.apply(rule) }.to raise_error(ActionPolicy::UnknownRule)
      end
    end

    it "lets an alias for index? work, as nothing defines index? first" do
      policy = policy_class do
        alias_rule :index?, to: :show?
        def show? = true
      end.new(nil, user: nil)

      expect(policy.apply(:index?)).to be(true)
    end

    it "answers new? with create? and edit? with update?" do
      policy = policy_class do
        def create? = true
        def update? = false
      end.new(nil, user: nil)

      expect(policy.apply(:new?)).to be(true)
      expect(policy.apply(:edit?)).to be(false)
    end

    # Action Policy caches each rule's answer on the policy (CachedApply), and
    # controllers keep one policy per record for the whole request.
    it "asks the rule again after the record changes, nested checks included" do
      event = build(:event)
      policy = policy_class do
        def show? = !record.demo_mode?
        def inner? = check?(:show?)
        def outer? = allowed_to?(:show?) && check?(:inner?)
      end.new(event, user: nil)

      expect(policy.apply(:outer?)).to be(true)

      event.demo_mode = true

      expect(policy.apply(:show?)).to be(false)
      expect(policy.apply(:outer?)).to be(false)
      expect(policy.apply_r(:outer?).reasons.details).to include(test: [:show?])
    end

    it "uses new? and edit? when the policy defines them" do
      policy = policy_class do
        def create? = false
        def new? = true
        def update? = false
        def edit? = true
      end.new(nil, user: nil)

      expect(policy.apply(:new?)).to be(true)
      expect(policy.apply(:edit?)).to be(true)
    end

    it "raises for new? when the policy has no create?" do
      policy = policy_class.new(nil, user: nil)

      expect { policy.apply(:new?) }.to raise_error(ActionPolicy::UnknownRule)
    end

    it "can scope relations" do
      klass = policy_class { relation_scope { |relation| relation.where(id: 0) } }

      expect(klass.new(nil, user: nil).apply_scope(Event.all, type: :active_record_relation).to_sql).to include('"events"."id" = 0')
    end

    it "looks up policies for other records" do
      asks_about_event = policy_class { def show? = allowed_to?(:show?, record.event) }
      policy = asks_about_event.new(build(:organizer_position), user: nil)

      hide_const("EventPolicy")
      expect { policy.apply(:show?) }.to raise_error(ActionPolicy::NotFound)

      stub_const("EventPolicy", Class.new(described_class) { def show? = true })
      expect(policy.apply(:show?)).to be(true)
    end
  end

  describe "looking up other policies" do
    it "uses top-level policies, not ones in its own namespace" do
      stub_const("Narrow::OuterPolicy", policy_class { def show? = allowed_to?(:show?, Event.new) })
      stub_const("Narrow::EventPolicy", Class.new(described_class) { def show? = false })
      stub_const("EventPolicy", Class.new(described_class) { def show? = true })

      expect(Narrow::OuterPolicy.new(nil, user: nil).apply(:show?)).to be(true)
    end

    it "hands the user and the token on to the other policy" do
      asks_about_event = policy_class { def show? = allowed_to?(:update?, record.event) }
      stub_const("EventPolicy", Class.new(described_class) { def update? = staff?(:write) })
      admin = create(:user, :make_admin)
      position = build(:organizer_position)
      api = ->(scopes) { Authz::ApiAccess.new(token: create(:api_token, user: admin, scopes:), resource: nil) }

      expect(asks_about_event.new(position, user: admin).apply(:show?)).to be(true)
      expect(asks_about_event.new(position, user: admin, api: api.call("admin:read")).apply(:show?)).to be(false)
      expect(asks_about_event.new(position, user: admin, api: api.call("admin:write")).apply(:show?)).to be(true)
      expect(asks_about_event.new(position, user: nil, api: api.call("admin:write")).apply(:show?)).to be(false)
    end

    it "hands the session on to the other policy" do
      asks_about_event = policy_class { def show? = allowed_to?(:update?, record.event) }
      stub_const("EventPolicy", Class.new(described_class) { def update? = superadmin? })
      superadmin = create(:user, access_level: :superadmin)
      position = build(:organizer_position)

      expect(asks_about_event.new(position, user: superadmin, user_session: create(:user_session, user: superadmin)).apply(:show?)).to be(true)
      expect(asks_about_event.new(position, user: superadmin).apply(:show?)).to be(false)
    end
  end

  describe "superadmin?" do
    let(:superadmin) { create(:user, access_level: :superadmin) }

    def superadmin_answer(user, user_session) = policy_class.new(nil, user:, user_session:).apply(:superadmin?)

    it "passes a superadmin on their own session, pretending or not" do
      expect(superadmin_answer(superadmin, create(:user_session, user: superadmin))).to be(true)

      superadmin.update!(pretend_is_not_admin: true)
      expect(superadmin_answer(superadmin, create(:user_session, user: superadmin))).to be(true)
    end

    it "refuses an admin impersonating a superadmin" do
      user_session = create(:user_session, user: superadmin, impersonated_by: create(:user, :make_admin))

      expect(superadmin_answer(superadmin, user_session)).to be(false)
    end

    it "refuses a superadmin with no session, as in v4 and Authz.for" do
      expect(superadmin_answer(superadmin, nil)).to be(false)
    end

    it "refuses admins and signed-out visitors" do
      admin = create(:user, :make_admin)

      expect(superadmin_answer(admin, create(:user_session, user: admin))).to be(false)
      expect(superadmin_answer(nil, nil)).to be(false)
    end
  end

  describe "staff and roles" do
    let(:event) { create(:event) }
    let(:klass) do
      policy_class do
        def membership_event = record
        %i[read write].each { |access| define_method(:"staff_#{access}?") { staff?(access) } }
        %i[reader member manager].each { |role| define_method(:"#{role}_role?") { send(:"#{role}?") } }
      end
    end

    def answers(user, api: nil)
      policy = klass.new(event, user:, api:)
      %i[staff_read? staff_write? reader_role? member_role? manager_role?].index_with { policy.apply(it) }
    end

    def api(scopes)
      Authz::ApiAccess.new(token: create(:api_token, scopes:), resource: nil)
    end

    context "on the web" do
      it "gives admins staff read and write, and every role" do
        expect(answers(create(:user, :make_admin)).values).to all(be(true))
      end

      # FOR NOW, like OrganizerPosition.role_at_least?; goes away when admins
      # come out of role checks.
      it "gives nobody a role when there's no org, not even admins" do
        admin = create(:user, :make_admin)
        policy = klass.new(nil, user: admin)

        expect(%i[reader_role? member_role? manager_role?].map { policy.apply(it) }).to all(be(false))
        expect(OrganizerPosition.role_at_least?(admin, nil, :reader)).to be(false)
      end

      it "gives auditors staff read only, and no role" do
        expect(answers(create(:user, :make_auditor))).to eq(staff_read?: true, staff_write?: false, reader_role?: false, member_role?: false, manager_role?: false)
      end

      it "honours an admin's \"pretend not to be admin\"" do
        expect(answers(create(:user, :make_admin, pretend_is_not_admin: true)).values).to all(be(false))
      end

      it "gives members their role and no staff access" do
        member = create(:organizer_position, event:, role: :member).user

        expect(answers(member)).to eq(staff_read?: false, staff_write?: false, reader_role?: true, member_role?: true, manager_role?: false)
      end

      it "gives a signed-out viewer nothing" do
        expect(answers(nil).values).to all(be(false))
      end
    end

    it "can't be asked for a staff level or a role as a rule" do
      policy = klass.new(event, user: create(:user, :make_admin))

      %i[staff? reader? member? manager?].each do |helper|
        expect { policy.apply(helper) }.to raise_error(ActionPolicy::UnknownRule)
      end
    end

    # FOR NOW, for model methods that check staff themselves.
    it "hands model methods the user with the token's admin scopes" do
      auditor = create(:user, :make_auditor)
      asks = policy_class { def show? = scoped_user.auditor? }

      expect(asks.new(event, user: auditor).apply(:show?)).to be(true)
      expect(asks.new(event, user: auditor, api: api("read")).apply(:show?)).to be(false)
      expect(asks.new(event, user: auditor, api: api("read admin:read")).apply(:show?)).to be(true)
    end

    it "refuses an unknown staff level" do
      asks = policy_class { def show? = staff?(:admin) }

      expect { asks.new(event, user: create(:user, :make_admin)).apply(:show?) }.to raise_error(ArgumentError, /admin/)
    end

    context "for a record with no org" do
      let(:klass) do
        policy_class do
          def membership_event = nil
          %i[reader member manager].each { |role| define_method(:"#{role}_role?") { send(:"#{role}?") } }
        end
      end

      # FOR NOW, like OrganizerPosition.role_at_least?: not even admins. Once
      # admins come out of role checks, this stays true for everyone.
      it "gives nobody a role" do
        organizer = create(:organizer_position, role: :manager).user
        answers = ->(user) { %i[reader_role? member_role? manager_role?].map { klass.new(nil, user:).apply(it) } }

        expect(answers.call(organizer)).to all(be(false))
        expect(answers.call(create(:user, :make_auditor))).to all(be(false))
        expect(answers.call(nil)).to all(be(false))
        expect(answers.call(create(:user, :make_admin))).to all(be(false))
      end
    end

    context "in the v4 API" do
      let(:admin) { create(:user, :make_admin) }

      it "gives a signed-out request nothing, whatever the token says" do
        expect(answers(nil, api: api("admin:read admin:write")).values).to all(be(false))
      end

      it "never lets a scope stand in for the role" do
        organizer = create(:organizer_position, event:, role: :reader).user

        expect(answers(organizer, api: api("admin:read admin:write"))).to eq(staff_read?: false, staff_write?: false, reader_role?: true, member_role?: false, manager_role?: false)
        expect(answers(create(:user, :make_auditor), api: api("admin:read admin:write"))).to eq(staff_read?: true, staff_write?: false, reader_role?: false, member_role?: false, manager_role?: false)
      end

      # Defensive: v4 answers 401 before a policy runs without a token.
      it "gives nothing for a token that is missing" do
        expect(answers(admin, api: Authz::ApiAccess.new(token: nil, resource: "cards")).values).to all(be(false))
      end

      it "matches whole scope names only" do
        token = create(:api_token, scopes: "admin:readonly admin:cards:readwrite xadmin:write")

        %w[read write].each do |level|
          expect(Authz::ApiAccess.new(token:, resource: "cards").admin_scope?(level)).to be(false)
        end
      end

      it "needs a token scope for staff access, like ApiAdminContext" do
        expect(answers(admin, api: api(""))).to eq(staff_read?: false, staff_write?: false, reader_role?: false, member_role?: false, manager_role?: false)
        expect(answers(admin, api: api("admin:read"))).to eq(staff_read?: true, staff_write?: false, reader_role?: false, member_role?: false, manager_role?: false)
        expect(answers(admin, api: api("admin:read admin:write")).values).to all(be(true))
      end

      it "ignores \"pretend not to be admin\", like ApiAdminContext" do
        admin.update!(pretend_is_not_admin: true)

        expect(answers(admin, api: api("admin:read admin:write")).values).to all(be(true))
      end

      it "counts a scope for the current resource only" do
        access = ->(resource) { Authz::ApiAccess.new(token: create(:api_token, scopes: "admin:cards:read"), resource:) }

        expect(access.call("cards").admin_scope?("read")).to be(true)
        expect(access.call(nil).admin_scope?("read")).to be(false)
        expect(access.call("users").admin_scope?("read")).to be(false)
      end

      it "agrees with ApiAdminContext" do
        token = create(:api_token, user: admin, scopes: "admin:read")
        context = ApiAdminContext.new(admin, token, resource: nil)

        expect(answers(context.principal, api: context.api_access).values_at(:staff_read?, :staff_write?)).to eq([context.auditor?, context.admin?])
      end
    end
  end

  describe "field declarations" do
    let(:declaring) do
      policy_class do
        public_field :memo
        sensitive :account_number, with: :view_numbers?
        secret :token

        def view_numbers? = user.present?
      end
    end

    it "shows public fields to anyone and secrets to no one" do
      policy = declaring.new(nil, user: create(:user, :make_admin))

      expect(policy.field_visible?(:memo)).to be(true)
      expect(policy.field_visible?(:token)).to be(false)
    end

    it "asks a sensitive field's rule" do
      expect(declaring.new(nil, user: create(:user)).field_visible?(:account_number)).to be(true)
      expect(declaring.new(nil, user: nil).field_visible?(:account_number)).to be(false)
    end

    it "raises for a field the policy doesn't declare" do
      expect { declaring.new(nil, user: nil).field_visible?(:email) }.to raise_error(ArgumentError, /doesn't declare email/)
    end

    it "needs a sensitive field's rule to be a rule" do
      expect { policy_class { sensitive :memo, with: :public } }.to raise_error(ArgumentError, /must name a rule/)
      expect { policy_class { sensitive :memo, with: "view?" } }.to raise_error(ArgumentError, /must name a rule/)
    end

    it "keeps a subclass's declarations off its parent" do
      child = Class.new(declaring) { secret :memo }

      expect(child.field_rules[:memo]).to eq(:secret)
      expect(declaring.field_rules[:memo]).to eq(:public)
      expect(described_class.field_rules).to be_empty
    end

    it "finds the model from the policy's name" do
      expect(AchTransferPolicy.record_class).to eq(AchTransfer)
      expect(User::EmailUpdatePolicy.record_class).to eq(User::EmailUpdate)
    end
  end

  describe "#scoped_user" do
    let(:event) { create(:event) }
    let(:asks) { policy_class { def show? = scoped_user.auditor? } }

    def api(user, scopes, resource: nil) = Authz::ApiAccess.new(token: create(:api_token, user:, scopes:), resource:)

    it "isn't a rule, and callers can't reach it" do
      expect(described_class.private_method_defined?(:scoped_user)).to be(true)
      expect(AuthorizationMatrix.rules(asks)).to eq([:show?])
    end

    it "answers staff checks as ApiAdminContext does for every persona and v4 scope" do
      users = {
        admin: create(:user, :make_admin),
        admin_pretending: create(:user, :make_admin, pretend_is_not_admin: true),
        auditor: create(:user, :make_auditor),
        nobody: create(:user),
      }
      both = policy_class do
        def show? = scoped_user.auditor?
        def update? = scoped_user.admin?
      end

      users.each do |name, user|
        ["read write", "read write admin:read", "read write admin:write", "read write admin:read admin:write"].each do |scopes|
          access = api(user, scopes)
          context = ApiAdminContext.new(user, access.token)
          policy = both.new(event, user:, api: access)

          expect([policy.apply(:show?), policy.apply(:update?)]).to eq([context.auditor?, context.admin?]), "#{name} with #{scopes}"
        end
        expect(both.new(event, user:).apply(:show?)).to eq(user.auditor?), "#{name} on the web"
        expect(both.new(event, user:).apply(:update?)).to eq(user.admin?), "#{name} on the web"
      end
    end

    it "keeps an admin scope for one resource to that resource" do
      auditor = create(:user, :make_auditor)

      expect(asks.new(event, user: auditor, api: api(auditor, "read admin:comments:read", resource: :comments)).apply(:show?)).to be(true)
      expect(asks.new(event, user: auditor, api: api(auditor, "read admin:comments:read", resource: :events)).apply(:show?)).to be(false)
      expect(asks.new(event, user: auditor, api: api(auditor, "read admin:comments:read")).apply(:show?)).to be(false)
    end

    it "is nil for a signed-out caller, in v4 too" do
      signed_out = policy_class { def show? = scoped_user.nil? }

      expect(signed_out.new(event, user: nil).apply(:show?)).to be(true)
      expect(signed_out.new(event, user: nil, api: Authz::ApiAccess.new(token: nil, resource: nil)).apply(:show?)).to be(true)
    end
  end
end
