# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::Checker do
  # Fresh classes per example: stub_const names an anonymous class for good the
  # first time, and strict Api::V3 lookups check that name.
  let(:allowing) do
    Class.new(ApplicationPolicy) do
      def show? = true
      def with_api? = user.present? && api.present?
      def with_session? = user_session.present?

      relation_scope { it.where(id: user.id) }
    end
  end

  let(:denying) do
    Class.new(ApplicationPolicy) do
      def show? = false
    end
  end

  let_it_be(:user) { create(:user) }

  it "passes the user and API access to the policy" do
    api = instance_double(Authz::ApiAccess, organization_limited?: false)

    expect(Authz.for(user, api:).allowed_to?(:with_api?, :thing, with: allowing)).to be(true)
    expect(Authz.for(user).allowed_to?(:with_api?, :thing, with: allowing)).to be(false)
  end

  it "passes the session to the policy when given one" do
    user_session = create(:user_session, user:)

    expect(Authz.for(user, user_session:).allowed_to?(:with_session?, :thing, with: allowing)).to be(true)
    expect(Authz.for(user).allowed_to?(:with_session?, :thing, with: allowing)).to be(false)
  end

  it "returns the record from authorize!, as controllers do" do
    expect(Authz.for(user).authorize!(:thing, to: :show?, with: allowing)).to eq(:thing)
  end

  it "raises a denial Authz::NotAuthorized rescues" do
    expect { Authz.for(user).authorize!(:thing, to: :show?, with: denying) }
      .to raise_error(Authz::NotAuthorized)
  end

  it "finds the record's top-level policy" do
    stub_const("EventPolicy", allowing)
    expect(Authz.for(nil).allowed_to?(:show?, Event.new)).to be(true)

    hide_const("EventPolicy")
    expect { Authz.for(nil).allowed_to?(:show?, Event.new) }.to raise_error(ActionPolicy::NotFound)
  end

  it "looks in Api::V3 when given it" do
    stub_const("EventPolicy", denying)
    stub_const("Api::V3::EventPolicy", allowing)

    expect(Authz.for(nil).allowed_to?(:show?, Event.new, namespace: Api::V3)).to be(true)
  end

  it "scopes a relation with the policy's scope" do
    stub_const("UserPolicy", allowing)
    create(:user)

    expect(Authz.for(user).authorized_scope(User.all)).to contain_exactly(user)
  end
end
