# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::Checker do
  allowing = Class.new(Authz::ApplicationPolicy) do
    def show? = true
    def with_api? = user.present? && api.present?

    relation_scope { it.where(id: user.id) }
  end

  denying = Class.new(Authz::ApplicationPolicy) do
    def show? = false
  end

  let(:user) { create(:user) }

  it "passes the user and API access to the policy" do
    api = instance_double(Authz::ApiAccess)

    expect(Authz.for(user, api:).allowed_to?(:with_api?, :thing, with: allowing)).to be(true)
    expect(Authz.for(user).allowed_to?(:with_api?, :thing, with: allowing)).to be(false)
  end

  it "returns the record from authorize!, as controllers do" do
    expect(Authz.for(user).authorize!(:thing, to: :show?, with: allowing)).to eq(:thing)
  end

  it "raises a denial Authz::NotAuthorized rescues" do
    expect { Authz.for(user).authorize!(:thing, to: :show?, with: denying) }
      .to raise_error(Authz::NotAuthorized)
  end

  it "finds the record's policy in Authz, never the Pundit one" do
    stub_const("Authz::EventPolicy", allowing)
    expect(Authz.for(nil).allowed_to?(:show?, Event.new)).to be(true)

    hide_const("Authz::EventPolicy")
    expect { Authz.for(nil).allowed_to?(:show?, Event.new) }.to raise_error(ActionPolicy::NotFound)
  end

  it "looks in a namespace inside Authz when given one" do
    stub_const("Authz::EventPolicy", denying)
    stub_const("Authz::Api::EventPolicy", allowing)

    expect(Authz.for(nil).allowed_to?(:show?, Event.new, namespace: Authz::Api)).to be(true)
  end

  it "scopes a relation with the policy's scope" do
    stub_const("Authz::UserPolicy", allowing)
    create(:user)

    expect(Authz.for(user).authorized_scope(User.all)).to contain_exactly(user)
  end
end
