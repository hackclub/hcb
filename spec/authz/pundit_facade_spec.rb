# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::PunditFacade do
  let(:authz_class) do
    Class.new(Authz::ApplicationPolicy) do
      def self.name = "Authz::EventPolicy"

      pre_check :deny_demo_orgs
      alias_rule :index?, to: :show?

      def show? = user.present?
      def update? = staff?(:write)
      def create? = true
      def staff_read? = staff?(:read)

      relation_scope { |relation| user ? relation : relation.none }

      private

      def deny_demo_orgs = (deny! if record&.demo_mode?)
    end
  end
  let(:facade) { described_class.for(authz_class) }
  let(:event) { create(:event) }
  let(:user) { create(:user) }

  it "answers each rule from the Authz policy" do
    expect(facade.new(user, event).show?).to be(true)
    expect(facade.new(nil, event).show?).to be(false)
    expect(facade.new(user, event).update?).to be(false)
  end

  it "forwards aliases whose target the Authz policy defines" do
    expect(facade.new(user, event).index?).to be(true)
    expect(facade.new(user, event).new?).to be(true)
    expect(facade.new(user, event).edit?).to be(false)
  end

  it "runs pre-checks, as Action Policy does" do
    expect(facade.new(user, create(:event, demo_mode: true)).show?).to be(false)
  end

  it "checks again after the record changes, as a Pundit policy does" do
    policy = facade.new(user, event)
    expect(policy.show?).to be(true)

    event.demo_mode = true

    expect(policy.show?).to be(false)
  end

  it "falls back to Pundit's defaults for rules the Authz policy doesn't have" do
    expect(facade.new(user, event).destroy?).to be(false)
  end

  it "works with Pundit's authorize" do
    expect(Pundit.authorize(user, event, :show?, policy_class: facade)).to eq(event)
    expect { Pundit.authorize(nil, event, :show?, policy_class: facade) }.to raise_error(Pundit::NotAuthorizedError)
  end

  it "turns the v4 API's ApiAdminContext into user and token scopes" do
    admin = create(:user, :make_admin)
    with_scope = ApiAdminContext.new(admin, create(:api_token, user: admin, scopes: "admin:read"))
    without_scope = ApiAdminContext.new(admin, create(:api_token, user: admin))

    expect(facade.new(with_scope, event).staff_read?).to be(true)
    expect(facade.new(without_scope, event).staff_read?).to be(false)
  end

  it "keeps helpers given in a block, such as permitted_attributes" do
    with_helpers = described_class.for(authz_class) { def permitted_attributes = user ? [:name] : [] }

    expect(with_helpers.new(user, event).permitted_attributes).to eq([:name])
    expect(with_helpers.new(user, event).show?).to be(true)
  end

  it "forwards rules only, never the Authz policy's helpers" do
    policy = facade.new(create(:user, :make_admin), event)

    expect(described_class.rules(authz_class)).to contain_exactly(:show?, :update?, :create?, :staff_read?, :index?, :new?, :edit?)
    %i[staff? reader? member? manager? deny_demo_orgs allowed_to? check?].each do |helper|
      expect(policy).not_to respond_to(helper)
    end
  end

  it "doesn't forward an alias whose target is missing or private" do
    hidden = Class.new(Authz::ApplicationPolicy) do
      alias_rule :index?, to: :show?
      alias_rule :destroy?, to: :archive?

      private

      def show? = true
    end

    expect(described_class.rules(hidden)).to be_empty
    expect(described_class.for(hidden).new(user, event).index?).to be(false)
    expect(described_class.for(hidden).new(user, event).destroy?).to be(false)
  end

  it "gives a v4 admin staff access only with the token scope for it" do
    admin = create(:user, :make_admin, pretend_is_not_admin: true)
    context = ->(scopes, resource = nil) { ApiAdminContext.new(admin, create(:api_token, user: admin, scopes:), resource:) }

    expect(facade.new(context.call(""), event).update?).to be(false)
    expect(facade.new(context.call("admin:read"), event).update?).to be(false)
    expect(facade.new(context.call("admin:write"), event).update?).to be(true)
    expect(facade.new(context.call("admin:comments:write"), event).update?).to be(false)
    expect(facade.new(context.call("admin:comments:write", "comments"), event).update?).to be(true)
    # On the web the same admin is pretending not to be one.
    expect(facade.new(admin, event).update?).to be(false)
  end

  it "resolves Pundit's policy_scope for a user and for the v4 API's ApiAdminContext" do
    event
    staff_only = described_class.for(Class.new(Authz::ApplicationPolicy) do
      def self.name = "Authz::EventPolicy"

      relation_scope { |relation| staff?(:read) ? relation : relation.none }
    end)
    stub_const("EventPolicy", staff_only)
    admin = create(:user, :make_admin)

    expect(Pundit.policy_scope!(admin, Event).all).to include(event)
    expect(Pundit.policy_scope!(ApiAdminContext.new(admin, create(:api_token, user: admin, scopes: "admin:read")), Event.all)).to include(event)
    expect(Pundit.policy_scope!(ApiAdminContext.new(admin, create(:api_token, user: admin, scopes: "")), Event.all)).to be_empty
    expect(Pundit.policy_scope!(user, Event.all)).to be_empty
    expect(Pundit.policy_scope!(nil, Event.all)).to be_empty
  end

  it "raises for a Scope the Authz policy doesn't define, instead of returning everything" do
    unscoped = described_class.for(Class.new(Authz::ApplicationPolicy) { def show? = true })

    expect { unscoped::Scope.new(user, Event.all).resolve }.to raise_error(ActionPolicy::UnknownScopeType)
  end

  context "with a base that has no default rules or Scope, like the v3 API's" do
    let(:facade) { described_class.for(authz_class, base: Api::ApplicationPolicy) }

    it "answers the Authz policy's rules and its own aliases" do
      expect(facade.new(user, event).show?).to be(true)
      expect(facade.new(user, event).index?).to be(true)
      expect(facade.new(user, event).update?).to be(false)
    end

    it "doesn't answer new? or edit?, or Pundit's defaults" do
      expect(described_class.rules(authz_class, Api::ApplicationPolicy)).to contain_exactly(:show?, :update?, :create?, :staff_read?, :index?)
      %i[new? edit? destroy?].each { expect(facade.new(user, event)).not_to respond_to(it) }
    end

    it "has no Scope" do
      expect(facade.const_defined?(:Scope)).to be(false)
    end
  end

  it "resolves Pundit's Scope with the Authz relation scope" do
    event

    expect(facade::Scope.new(user, Event.all).resolve).to include(event)
    expect(facade::Scope.new(nil, Event.all).resolve).to be_empty
  end
end
