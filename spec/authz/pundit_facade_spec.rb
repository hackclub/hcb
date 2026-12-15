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

  it "resolves Pundit's Scope with the Authz relation scope" do
    event

    expect(facade::Scope.new(user, Event.all).resolve).to include(event)
    expect(facade::Scope.new(nil, Event.all).resolve).to be_empty
  end
end
