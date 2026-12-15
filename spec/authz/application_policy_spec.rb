# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::ApplicationPolicy do
  def policy_class(&block)
    Class.new(described_class) do
      def self.name = "Authz::TestPolicy"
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

    it "answers new? with create? and edit? with update?, like Pundit's base" do
      policy = policy_class do
        def create? = true
        def update? = false
      end.new(nil, user: nil)

      expect(policy.apply(:new?)).to be(true)
      expect(policy.apply(:edit?)).to be(false)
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

    it "looks up policies for other records in Authz only" do
      asks_about_event = policy_class { def show? = allowed_to?(:show?, record.event) }
      policy = asks_about_event.new(build(:organizer_position), user: nil)

      # Never the Pundit EventPolicy
      expect { policy.apply(:show?) }.to raise_error(ActionPolicy::NotFound)

      stub_const("Authz::EventPolicy", Class.new(described_class) { def show? = true })
      expect(policy.apply(:show?)).to be(true)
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

    context "in the v4 API" do
      let(:admin) { create(:user, :make_admin) }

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
end
